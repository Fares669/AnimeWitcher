import 'dart:async';
import 'dart:convert';

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/router/app_router.dart';
import 'package:animewitcher/core/services/artwork_fallback_service.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/search/presentation/search_domain.dart';
import 'package:animewitcher/features/search/presentation/search_provider.dart';
import 'package:animewitcher/features/search/presentation/search_screen.dart';
import 'package:animewitcher/features/search/presentation/widgets/phone_suggestion_box.dart';
import 'package:animewitcher/features/search/presentation/widgets/search_result_section.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
// Use the same Material compatibility types as SearchScreen.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import '../../../support/memory_storage_service.dart';
import '../../../support/native_details_seed_transport.dart';
import '../../../support/widget_completion.dart';

const _oldQuery = 'عنوان قديم';
const _newQuery = 'عنوان أحدث';
const _staleCharacterRows = 24;
const _expectCharacterCancellation = bool.fromEnvironment(
  'AW_EXPECT_CHARACTER_CANCELLATION',
  defaultValue: true,
);
const _runtimeCatalogKey = 'synthetic-runtime-character-catalog';
const _mediaIndexes = ['series', 'all_animation', 'manga_views_desc'];
const _indexes = [..._mediaIndexes, 'characters'];
const _rowsPerMedia = 12;
const _jsonHeaders = <String, List<String>>{
  Headers.contentTypeHeader: ['application/json'],
};

/// The body has started, including headers and a JSON prefix. Dio must cancel
/// the subscription rather than simply ignoring the already parsed result.
class _HeldBody {
  _HeldBody(this.index, this.token, {this.method = 'POST'}) {
    _controller = StreamController<Uint8List>(
      onListen: () {
        started = true;
        _controller.add(Uint8List.fromList(utf8.encode('{"hits":')));
      },
      onCancel: () {
        if (!completed) aborted = true;
      },
    );
  }

  final String index;
  final CancelToken? token;
  final String method;
  int deliveredRows = 0;
  int deliveredSuffixBytes = 0;
  late final StreamController<Uint8List> _controller;
  bool started = false;
  bool completed = false;
  bool aborted = false;

  ResponseBody get stream =>
      ResponseBody(_controller.stream, 200, headers: _jsonHeaders);

  void release() {
    if (_controller.isClosed) return;
    if (!aborted) {
      completed = true;
      final rows = _hits('Expired', index);
      final suffix = utf8.encode('${jsonEncode(rows)},"nbPages":1}');
      deliveredRows = rows.length;
      deliveredSuffixBytes = suffix.length;
      _controller.add(Uint8List.fromList(suffix));
    }
    unawaited(_controller.close());
  }
}

List<Map<String, Object>> _hits(String title, String index) => [
  for (
    var i = 0;
    i <
        (index == 'characters'
            ? (title == 'Expired' ? _staleCharacterRows : 1)
            : _rowsPerMedia);
    i++
  )
    {'objectID': '$title-$index-$i', 'name': '$title $index $i', 'likes': i},
];

class _OfflineCatalogApi implements HttpClientAdapter {
  _OfflineCatalogApi({
    this.runtimeCharacterKey = false,
    this.cancelUntokenedFirstHost = false,
    this.heldConstants,
    this.holdObsoleteBodies = true,
  });

  final bool runtimeCharacterKey;
  final bool cancelUntokenedFirstHost;
  final Completer<void>? heldConstants;
  final bool holdObsoleteBodies;
  final constantsStarted = Completer<void>();
  final constantsTokens = <CancelToken?>[];
  final characterCalls = <(String, String, String, String?, CancelToken?)>[];
  final held = <_HeldBody>[];
  final later = <(String, String, CancelToken?)>[];
  final unexpected = <Uri>[];
  final seedDocuments = <String>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final uri = options.uri;
    final seeds = nativeDetailsSeedDocuments(options);
    if (seeds != null) {
      seedDocuments.addAll(seeds);
      return ResponseBody.fromString(
        jsonEncode(missingNativeDetailsSeeds(seeds)),
        200,
        headers: _jsonHeaders,
      );
    }
    if (uri.path.endsWith('/Settings/constants')) {
      constantsTokens.add(options.cancelToken);
      if (!constantsStarted.isCompleted) constantsStarted.complete();
      await heldConstants?.future;
      return ResponseBody.fromString(
        jsonEncode({
          'fields': {
            'load_servers_type': {'stringValue': 'fixture'},
            if (runtimeCharacterKey)
              'search_settings': {
                'mapValue': {
                  'fields': {
                    'api_key': {'stringValue': _runtimeCatalogKey},
                  },
                },
              },
          },
        }),
        200,
        headers: _jsonHeaders,
      );
    }
    if (uri.path.endsWith('/services/search')) {
      return ResponseBody.fromString('{}', 200, headers: _jsonHeaders);
    }
    final parts = uri.pathSegments;
    if (!(uri.host.endsWith('.algolia.net') ||
            uri.host.endsWith('.algolianet.com')) ||
        parts.length != 4 ||
        parts[1] != 'indexes' ||
        !_indexes.contains(parts[2])) {
      // The initial, empty character browse reads service configuration; it
      // isn't part of the held nonempty search below.
      if (uri.path.contains('/documents/')) {
        return ResponseBody.fromString('{}', 200, headers: _jsonHeaders);
      }
      unexpected.add(uri);
      return ResponseBody.fromString('{}', 400, headers: _jsonHeaders);
    }
    final index = parts[2];
    final params = options.method == 'GET'
        ? uri.queryParameters
        : Uri.splitQueryString(
            (options.data as Map<String, dynamic>)['params'] as String,
          );
    final query = params['query'];
    if (index == 'characters') {
      expect(options.method, runtimeCharacterKey ? 'GET' : 'POST');
      expect(parts[3], runtimeCharacterKey ? 'browse' : 'query');
      characterCalls.add((
        query ?? '',
        options.method,
        uri.host,
        options.headers['X-Algolia-API-Key'] as String?,
        options.cancelToken,
      ));
      if (cancelUntokenedFirstHost && uri.host.contains('-dsn.')) {
        expect(options.cancelToken, isNull);
        throw DioException.requestCancelled(
          requestOptions: options,
          reason: 'fixture',
        );
      }
    }
    if (holdObsoleteBodies &&
        query == _oldQuery &&
        !held.any((request) => request.index == index)) {
      final request = _HeldBody(
        index,
        options.cancelToken,
        method: options.method,
      );
      held.add(request);
      return request.stream;
    }
    if (query != null && query.isNotEmpty) {
      later.add((query, index, options.cancelToken));
    }
    // One failed category should not discard the other instant suggestions.
    if (query == _newQuery && index == 'manga_views_desc') {
      return ResponseBody.fromString('{}', 400, headers: _jsonHeaders);
    }
    return ResponseBody.fromString(
      jsonEncode({
        'hits': query == null || query.isEmpty
            ? const <Map<String, Object>>[]
            : _hits('Current', index),
        'nbPages': 1,
      }),
      200,
      headers: _jsonHeaders,
    );
  }

  @override
  void close({bool force = false}) {
    for (final body in held) {
      body.release();
    }
  }
}

const _expectCommittedCancellation = true;
const _oldCommittedQuery = 'عنوان سابق';
const _newCommittedQuery = 'عنوان جديد';

class _CommittedOfflineApi implements HttpClientAdapter {
  _CommittedOfflineApi(this.index);

  final String index;
  final held = <_HeldBody>[];
  final calls = <(String, int, CancelToken?)>[];
  final unexpected = <Uri>[];
  final seedDocuments = <String>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final uri = options.uri;
    final seeds = nativeDetailsSeedDocuments(options);
    if (seeds != null) {
      seedDocuments.addAll(seeds);
      return ResponseBody.fromString(
        jsonEncode(missingNativeDetailsSeeds(seeds)),
        200,
        headers: _jsonHeaders,
      );
    }
    if (uri.path.endsWith('/Settings/constants')) {
      return ResponseBody.fromString(
        '{"fields":{"load_servers_type":{"stringValue":"fixture"}}}',
        200,
        headers: _jsonHeaders,
      );
    }
    if (uri.path.endsWith('/services/search')) {
      return ResponseBody.fromString('{}', 200, headers: _jsonHeaders);
    }
    final parts = uri.pathSegments;
    if (!uri.host.endsWith('.algolia.net') ||
        parts.length != 4 ||
        parts[1] != 'indexes' ||
        parts[2] != index) {
      if (uri.path.contains('/documents/')) {
        return ResponseBody.fromString('{}', 200, headers: _jsonHeaders);
      }
      unexpected.add(uri);
      return ResponseBody.fromString('{}', 400, headers: _jsonHeaders);
    }
    final body = options.data as Map<String, dynamic>;
    final params = Uri.splitQueryString(body['params'] as String);
    final query = params['query'] ?? '';
    final page = int.parse(params['page'] ?? '0');
    if (query.isNotEmpty) {
      calls.add((query, page, options.cancelToken));
    }
    if (query == _oldCommittedQuery && page == 1) {
      final request = _HeldBody(index, options.cancelToken);
      held.add(request);
      return request.stream;
    }
    final hits = <Map<String, Object>>[
      if (query.isNotEmpty && page == 0)
        for (var i = 0; i < 30; i++)
          {'objectID': '$query-$i', 'name': '$query $i'},
      if (query == _newCommittedQuery && page == 1) ...[
        {'objectID': '$query-0', 'name': 'نسخة مكررة لا تعرض'},
        {'objectID': '$query-last', 'name': 'نتيجة مضافة'},
      ],
    ];
    return ResponseBody.fromString(
      jsonEncode({'hits': hits, 'nbPages': query.isEmpty ? 1 : 2}),
      200,
      headers: _jsonHeaders,
    );
  }

  @override
  void close({bool force = false}) {
    for (final body in held) {
      body.release();
    }
  }
}

class _ObservedNative extends AnimeWitcherNativeProvider {
  _ObservedNative(Dio dio, StorageService storage)
    : super(
        dio,
        SettingsRepository(storage),
        algoliaSearchApiKey: 'synthetic-offline-fixture-only',
      );

  final expiredMappedRows = <String, int>{};

  Future<ProviderMediaPage> _observe(
    String index,
    Future<ProviderMediaPage> read,
  ) async {
    final page = await read;
    expiredMappedRows[index] =
        (expiredMappedRows[index] ?? 0) +
        page.items.where((item) => item.title.startsWith('Expired')).length;
    return page;
  }

  @override
  Future<ProviderMediaPage> searchPage(
    String query,
    ProviderSearchFilters filters, {
    int offset = 0,
    int limit = 30,
    CancelToken? cancelToken,
  }) => _observe(
    'series',
    super.searchPage(
      query,
      filters,
      offset: offset,
      limit: limit,
      cancelToken: cancelToken,
    ),
  );

  @override
  Future<ProviderMediaPage> searchAnimationPage(
    String query,
    ProviderSearchFilters filters, {
    int offset = 0,
    int limit = 30,
    CancelToken? cancelToken,
  }) => _observe(
    'all_animation',
    super.searchAnimationPage(
      query,
      filters,
      offset: offset,
      limit: limit,
      cancelToken: cancelToken,
    ),
  );

  @override
  Future<ProviderMediaPage> searchMangaPage(
    String query,
    ProviderSearchFilters filters, {
    int offset = 0,
    int limit = 30,
    CancelToken? cancelToken,
  }) => _observe(
    'manga_views_desc',
    super.searchMangaPage(
      query,
      filters,
      offset: offset,
      limit: limit,
      cancelToken: cancelToken,
    ),
  );
}

class _Manager extends ExtensionManager {
  _Manager(this.source);
  final AnimeWitcherProvider source;

  @override
  List<AnimeWitcherProvider> build() => [source];
}

class _OfflineArtwork extends ArtworkFallbackService {
  _OfflineArtwork(super.dio, super.storage);

  @override
  Future<({String? cover, String? banner})> mangaArtwork({
    int? malId,
    String title = '',
  }) async => (cover: null, banner: null);
}

class _IgnoresCancellation extends _ObservedNative {
  _IgnoresCancellation(super.dio, super.storage, this.packageName);

  @override
  final String packageName;
  final calls = <(CancelToken?, Completer<List<MultimediaItem>>)>[];

  @override
  Future<List<MultimediaItem>> search(
    String query, {
    CancelToken? cancelToken,
  }) {
    final result = Completer<List<MultimediaItem>>();
    calls.add((cancelToken, result));
    return result.future;
  }

  @override
  Future<ProviderCharacterPage> searchCharacterPage(
    String query, {
    int page = 0,
    CancelToken? cancelToken,
  }) async => ProviderCharacterPage(
    items: [Actor(name: 'Current character', id: 'current')],
    page: page,
    hasMore: false,
  );
}

class _ActiveSelection extends ActiveProvider {
  _ActiveSelection(this.initial);
  final AnimeWitcherProvider initial;

  @override
  AnimeWitcherProvider? build() => initial;
  @override
  Future<void> set(AnimeWitcherProvider? provider) async => state = provider;
}

enum _Reset { clear, shortQuery, account, domain, provider, dispose }

MultimediaItem _item(String title) => MultimediaItem(
  url: 'https://fixture.invalid/$title',
  title: title,
  posterUrl: '',
  contentType: MultimediaContentType.anime,
);

void main() {
  for (final (domain, index) in const [
    (SearchDomain.anime, 'series'),
    (SearchDomain.animation, 'all_animation'),
  ]) {
    testWidgets('committed native ${domain.name} cancels an obsolete body', (
      tester,
    ) async {
      final oldPlatform = debugDefaultTargetPlatformOverride;
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(412, 690);
      addTearDown(() {
        debugDefaultTargetPlatformOverride = oldPlatform;
        tester.view.reset();
      });
      final storage = MemoryStorageService();
      final adapter = _CommittedOfflineApi(index);
      final dio = Dio()..httpClientAdapter = adapter;
      final source = _ObservedNative(dio, storage);
      addTearDown(() => dio.close(force: true));
      final container = ProviderContainer(
        overrides: [
          storageServiceProvider.overrideWithValue(storage),
          artworkFallbackServiceProvider.overrideWithValue(
            _OfflineArtwork(dio, storage),
          ),
          extensionManagerProvider.overrideWith(() => _Manager(source)),
          activeProviderProvider.overrideWithValue(source),
          deviceProfileProvider.overrideWith(
            (_) async => const DeviceProfile(),
          ),
        ],
      );
      addTearDown(container.dispose);
      container.read(searchDomainProvider.notifier).set(domain);
      final opened = <DetailsRouteExtra>[];
      final router = GoRouter(
        routes: [
          GoRoute(path: '/', builder: (_, _) => const SearchScreen()),
          GoRoute(
            path: '/details',
            builder: (_, state) {
              opened.add(state.extra! as DetailsRouteExtra);
              return const Scaffold(body: Text('تفاصيل النتيجة'));
            },
          ),
        ],
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(
            routerConfig: router,
            locale: const Locale('ar'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
          ),
        ),
      );
      final field = find.byType(TextField);
      final section = find.byType(SearchResultSection);
      List<MultimediaItem> results() =>
          tester.widget<SearchResultSection>(section).results;
      final scroll = find
          .descendant(
            of: find.byType(CustomScrollView),
            matching: find.byType(Scrollable),
          )
          .first;
      ScrollPosition position() =>
          tester.state<ScrollableState>(scroll).position;
      SearchAggregateState state() =>
          container.read(searchPagedResultsProvider);

      Future<void> submit(String query) async {
        await tester.enterText(field, query);
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await pumpUntil(
          tester,
          () =>
              section.evaluate().length == 1 &&
              results().length >= 30 &&
              results().first.title == '$query 0',
          'actual submitted page for $query',
        );
      }

      expect(Directionality.of(tester.element(field)), TextDirection.rtl);
      await submit(_oldCommittedQuery);
      position().jumpTo(position().maxScrollExtent);
      await pumpUntil(
        tester,
        () => adapter.held.length == 1 && adapter.held.single.started,
        'actual scroll starts old next-page JSON streaming',
      );
      final obsolete = adapter.held.single;
      expect(state().isLoadingMore, isTrue);
      expect(obsolete.token != null, _expectCommittedCancellation);

      await submit(_newCommittedQuery);
      // The request count is the same. The difference is whether Dio
      // cancelled this already-started response before the suffix arrived.
      await tester.pump();
      obsolete.release();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));
      final expectedStaleRows = _expectCommittedCancellation
          ? 0
          : _rowsPerMedia;
      final staleRows = source.expiredMappedRows[index] ?? 0;
      expect(obsolete.aborted, _expectCommittedCancellation);
      expect(obsolete.completed, !_expectCommittedCancellation);
      expect(staleRows, expectedStaleRows);
      expect(results().map((item) => item.title), [
        for (var i = 0; i < 30; i++) '$_newCommittedQuery $i',
      ]);
      expect(state().hasMore, isTrue);

      position().jumpTo(position().maxScrollExtent);
      await pumpUntil(
        tester,
        () => !state().hasMore && results().length == 31,
        'replacement query appends in order and retains first duplicate',
      );
      expect(results().map((item) => item.title), [
        for (var i = 0; i < 30; i++) '$_newCommittedQuery $i',
        'نتيجة مضافة',
      ]);
      expect(state().nextOffset, 60);
      expect(find.byType(PhoneSuggestionBox), findsNothing);
      expect(adapter.calls.map((call) => (call.$1, call.$2)), [
        (_oldCommittedQuery, 0),
        (_oldCommittedQuery, 1),
        (_newCommittedQuery, 0),
        (_newCommittedQuery, 1),
      ]);
      expect(adapter.unexpected, isEmpty);
      expect(
        adapter.seedDocuments.every(
          (document) => !document.contains('/anime_list/Expired-'),
        ),
        isTrue,
      );
      final tokens = adapter.calls.map((call) => call.$3).toList();
      if (_expectCommittedCancellation) {
        expect(tokens.toSet(), hasLength(4));
        expect(tokens.where((token) => token!.isCancelled), [obsolete.token]);
      } else {
        expect(tokens, everyElement(isNull));
      }

      final url = results().last.url;
      position().jumpTo(position().maxScrollExtent);
      await tester.pump();
      final card = find.byKey(ValueKey(url));
      await pumpUntil(
        tester,
        () => card.evaluate().isNotEmpty,
        'replacement appended card is visible',
      );
      await tester.ensureVisible(card);
      await tester.pump();
      await tester.tap(card);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump();
      expect(find.text('تفاصيل النتيجة'), findsOneWidget);
      expect(opened.map((extra) => extra.item.url), everyElement(url));
      router.pop();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump();
      expect(results().last.url, url);
      expect(adapter.calls, hasLength(4));
      expect(tester.takeException(), isNull);
      debugPrint(
        'C20_COMMITTED ${domain.name} oldBodiesCompleted='
        '${obsolete.completed ? 1 : 0} oldMappedRows=$staleRows '
        'starts=${adapter.calls.length} visible=${results().length}',
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });
  }

  for (final (runtimeKey, submit) in [
    (false, false),
    (false, true),
    (true, false),
    (true, true),
  ]) {
    final protocol = runtimeKey ? 'GET' : 'POST';
    testWidgets(
      submit
          ? '$protocol submit releases stale suggestion bodies, not the submitted query'
          : '$protocol replacing an RTL query releases stale suggestion bodies',
      (tester) async {
        final oldPlatform = debugDefaultTargetPlatformOverride;
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(412, 760);
        addTearDown(() {
          debugDefaultTargetPlatformOverride = oldPlatform;
          tester.view.reset();
        });
        final storage = MemoryStorageService();
        final adapter = _OfflineCatalogApi(runtimeCharacterKey: runtimeKey);
        final dio = Dio()..httpClientAdapter = adapter;
        final native = _ObservedNative(dio, storage);
        addTearDown(() => dio.close(force: true));
        final container = ProviderContainer(
          overrides: [
            storageServiceProvider.overrideWithValue(storage),
            artworkFallbackServiceProvider.overrideWithValue(
              _OfflineArtwork(dio, storage),
            ),
            extensionManagerProvider.overrideWith(() => _Manager(native)),
            activeProviderProvider.overrideWithValue(native),
            deviceProfileProvider.overrideWith(
              (_) async => const DeviceProfile(),
            ),
          ],
        );
        addTearDown(container.dispose);
        container.read(searchDomainProvider.notifier).set(SearchDomain.all);
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const MaterialApp(
              home: SearchScreen(),
              locale: Locale('ar'),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
            ),
          ),
        );
        final field = find.byType(TextField);
        expect(Directionality.of(tester.element(field)), TextDirection.rtl);
        await tester.enterText(field, _oldQuery);
        await tester.pump(const Duration(milliseconds: 349));
        expect(adapter.held, isEmpty);
        await pumpUntil(
          tester,
          () =>
              adapter.held.length == 4 &&
              adapter.held.every((body) => body.started),
          'all four suggestions have started streaming',
        );
        final staleMedia = adapter.held
            .where((body) => _mediaIndexes.contains(body.index))
            .toList();
        final staleCharacter = adapter.held.singleWhere(
          (body) => body.index == 'characters',
        );
        expect(staleMedia.map((body) => body.token).toSet(), hasLength(1));
        expect(staleMedia.first.token, isNotNull);
        expect(staleCharacter.method, protocol);
        if (_expectCharacterCancellation) {
          expect(staleCharacter.token, same(staleMedia.first.token));
        } else {
          expect(staleCharacter.token, isNull);
        }
        expect(adapter.constantsTokens, [null]);

        if (submit) {
          // This submits the exact same text while its instant result is live.
          await tester.testTextInput.receiveAction(TextInputAction.search);
        } else {
          await tester.enterText(field, _newQuery);
        }
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 10));
        expect(staleMedia.where((body) => body.aborted), hasLength(3));
        expect(staleMedia.where((body) => body.completed), isEmpty);
        expect(staleCharacter.aborted, _expectCharacterCancellation);

        final query = submit ? _oldQuery : _newQuery;
        await pumpUntil(
          tester,
          () => adapter.later.where((call) => call.$1 == query).length == 4,
          'separate current search for all four categories',
        );
        final currentMedia = adapter.later.where(
          (call) => call.$1 == query && _mediaIndexes.contains(call.$2),
        );
        expect(currentMedia, hasLength(3));
        expect(
          currentMedia.every(
            (call) =>
                !identical(call.$3, staleMedia.first.token) &&
                call.$3?.isCancelled != true,
          ),
          isTrue,
        );

        if (submit) {
          await pumpUntil(
            tester,
            () =>
                !container.read(searchPagedResultsProvider).isLoading &&
                container.read(searchPagedResultsProvider).results.length == 3,
            'the currently submitted results',
          );
          expect(find.byType(SearchResultSection), findsWidgets);
          expect(find.byType(PhoneSuggestionBox), findsNothing);
          final state = container.read(searchPagedResultsProvider);
          expect(
            state.results.map((group) => group.results.first.title),
            _mediaIndexes.map((index) => 'Current $index 0'),
          );
        } else {
          await pumpUntil(
            tester,
            () => !container.read(searchSuggestionControllerProvider).isLoading,
            'the current suggestions',
          );
          expect(find.byType(PhoneSuggestionBox), findsOneWidget);
          final state = container.read(searchSuggestionControllerProvider);
          expect(state.items.first.title, 'Current series 0');
          expect(state.animation.first.title, 'Current all_animation 0');
          expect(state.manga, isEmpty);
          expect(state.characters.single.name, 'Current characters 0');
        }

        for (final body in adapter.held) {
          body.release();
        }
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 40));
        expect(staleCharacter.completed, !_expectCharacterCancellation);
        expect(staleMedia.where((body) => body.completed), isEmpty);
        expect(
          staleCharacter.deliveredRows,
          _expectCharacterCancellation ? 0 : _staleCharacterRows,
        );
        expect(
          staleCharacter.deliveredSuffixBytes,
          _expectCharacterCancellation ? 0 : greaterThan(0),
        );
        expect(adapter.characterCalls.map((call) => call.$1), [
          _oldQuery,
          query,
        ]);
        final expectedKey = runtimeKey
            ? _runtimeCatalogKey
            : 'synthetic-offline-fixture-only';
        expect(
          adapter.characterCalls.map((call) => call.$4),
          everyElement(expectedKey),
        );
        final currentCharacterToken = adapter.characterCalls.last.$5;
        if (submit || !_expectCharacterCancellation) {
          expect(currentCharacterToken, isNull);
        } else {
          expect(currentCharacterToken, isNotNull);
          expect(currentCharacterToken!.isCancelled, isFalse);
          expect(currentCharacterToken, isNot(same(staleCharacter.token)));
        }
        debugPrint(
          'AW_CHARACTER_CANCEL protocol=$protocol submit=$submit starts=${adapter.characterCalls.length} '
          'oldCompleted=${staleCharacter.completed ? 1 : 0} rows=${staleCharacter.deliveredRows} '
          'suffixBytes=${staleCharacter.deliveredSuffixBytes} settings=${adapter.constantsTokens.length}',
        );
        expect(
          native.expiredMappedRows.values.fold(0, (n, rows) => n + rows),
          0,
        );
        expect(find.textContaining('Expired'), findsNothing);
        if (submit) {
          expect(
            container.read(searchSuggestionControllerProvider).hasResults,
            isFalse,
          );
          expect(
            container.read(searchPagedResultsProvider).characters.single.name,
            'Current characters 0',
          );
        } else {
          expect(
            container
                .read(searchSuggestionControllerProvider)
                .characters
                .single
                .name,
            'Current characters 0',
          );
        }
        expect(adapter.unexpected, isEmpty);
        expect(
          adapter.seedDocuments.every(
            (document) => document.contains('/anime_list/Current-'),
          ),
          isTrue,
        );
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );
  }
  test(
    'legacy untokened character GET preserves cancel-shaped host fallback',
    () async {
      final storage = MemoryStorageService();
      final adapter = _OfflineCatalogApi(
        runtimeCharacterKey: true,
        cancelUntokenedFirstHost: true,
      );
      final dio = Dio()..httpClientAdapter = adapter;
      addTearDown(() => dio.close(force: true));
      final source = _ObservedNative(dio, storage);

      final result = await source.searchCharacterPage('بدون رمز إلغاء');
      expect(result.items.single.name, 'Current characters 0');
      expect(adapter.characterCalls, hasLength(2));
      expect(adapter.characterCalls.first.$3, endsWith('-dsn.algolia.net'));
      expect(adapter.characterCalls.last.$3, endsWith('-1.algolianet.com'));
      expect(
        adapter.characterCalls.map((request) => request.$5),
        everyElement(isNull),
      );
      expect(adapter.constantsTokens, [null]);
    },
  );

  test('obsolete character search only cancels its own work after shared settings', () async {
    final storage = MemoryStorageService();
    final settings = Completer<void>();
    final adapter = _OfflineCatalogApi(
      heldConstants: settings,
      holdObsoleteBodies: false,
    );
    final dio = Dio()..httpClientAdapter = adapter;
    final source = _ObservedNative(dio, storage);
    addTearDown(() => dio.close(force: true));

    // The exact fixture runs against both API versions. The four real
    // SearchScreen cases above verify that the UI supplies this same token.
    final token = CancelToken();
    final obsolete = Function.apply(
      source.searchCharacterPage,
      [_oldQuery],
      {if (_expectCharacterCancellation) #cancelToken: token},
    ) as Future<ProviderCharacterPage>;
    final oldResult = _expectCharacterCancellation
        ? expectLater(
            obsolete,
            throwsA(
              isA<DioException>().having(
                CancelToken.isCancel,
                'canceled',
                true,
              ),
            ),
          )
        : obsolete.then<void>((page) {
            expect(page.items.single.name, 'Current characters 0');
          });
    await adapter.constantsStarted.future;
    final submitted = source.searchCharacterPage(_newQuery);
    expect(adapter.constantsTokens, [null]);
    expect(adapter.characterCalls, isEmpty);
    token.cancel('new query');
    settings.complete();
    await oldResult;
    expect((await submitted).items.single.name, 'Current characters 0');
    expect(adapter.constantsTokens, [null]);
    expect(
      adapter.characterCalls.map((call) => call.$1),
      unorderedEquals([
        if (!_expectCharacterCancellation) _oldQuery,
        _newQuery,
      ]),
    );
    expect(adapter.characterCalls.map((call) => call.$5), everyElement(isNull));
    debugPrint(
      'AW_CHARACTER_CONFIG starts=${adapter.characterCalls.length} settings=${adapter.constantsTokens.length}',
    );
  });

  for (final reset in _Reset.values) {
    testWidgets('suggestion reset: ${reset.name}', (tester) async {
      final storage = MemoryStorageService();
      final dio = Dio()..httpClientAdapter = _OfflineCatalogApi();
      addTearDown(() => dio.close(force: true));
      final original = _IgnoresCancellation(dio, storage, 'offline.original');
      final alternate = _IgnoresCancellation(dio, storage, 'offline.alternate');
      final container = ProviderContainer(
        overrides: [
          extensionManagerProvider.overrideWith(() => _Manager(original)),
          activeProviderProvider.overrideWith(() => _ActiveSelection(original)),
        ],
      );
      if (reset != _Reset.dispose) addTearDown(container.dispose);
      final transitions = <SearchSuggestionState>[];
      final subscription = container.listen(
        searchSuggestionControllerProvider,
        (_, next) => transitions.add(next),
      );
      addTearDown(subscription.close);
      final controller = container.read(
        searchSuggestionControllerProvider.notifier,
      );
      if (reset == _Reset.account) {
        controller.onQueryChanged('x');
        transitions.clear();
        container.read(accountDataRevisionProvider.notifier).bump();
        expect(transitions, isEmpty, reason: 'short-query state is unchanged');
      }
      controller.onQueryChanged(_oldQuery);
      await tester.pump(const Duration(milliseconds: 351));
      transitions.clear();
      final (token, oldBody) = original.calls.single;
      expect(token, isNotNull);
      expect(token!.isCancelled, isFalse);

      switch (reset) {
        case _Reset.clear:
          controller.clear();
        case _Reset.shortQuery:
          controller.onQueryChanged('x');
        case _Reset.account:
          container.read(accountDataRevisionProvider.notifier).bump();
        case _Reset.domain:
          container
              .read(searchDomainProvider.notifier)
              .set(SearchDomain.characters);
        case _Reset.provider:
          await container.read(activeProviderProvider.notifier).set(alternate);
        case _Reset.dispose:
          container.dispose();
      }
      expect(token.isCancelled, isTrue);
      if (reset == _Reset.account ||
          reset == _Reset.provider ||
          reset == _Reset.domain) {
        expect(transitions, hasLength(1));
        expect(transitions.single.query, _oldQuery);
        expect(transitions.single.isLoading, isTrue);
        expect(transitions.single.hasResults, isFalse);
      }
      await tester.pump(const Duration(milliseconds: 351));
      final nextProvider = reset == _Reset.account
          ? original
          : reset == _Reset.provider
          ? alternate
          : null;
      if (nextProvider != null) {
        final (newToken, newBody) = nextProvider.calls.last;
        expect(newToken, isNotNull);
        expect(newToken, isNot(same(token)));
        expect(newToken!.isCancelled, isFalse);
        newBody.complete([_item('Current')]);
        await tester.pump();
      }

      // Like an adapter or WebView that cannot be interrupted, this fake
      // finishes despite the token. Its stale result must still be ignored.
      oldBody.complete([_item('Expired')]);
      await tester.pump();
      if (reset == _Reset.dispose) {
        expect(tester.takeException(), isNull);
        return;
      }
      final state = container.read(searchSuggestionControllerProvider);
      expect(state.isLoading, isFalse);
      if (nextProvider != null) {
        expect(state.items.single.title, 'Current');
      } else if (reset == _Reset.domain) {
        expect(state.items, isEmpty);
        expect(state.characters.single.name, 'Current character');
      } else {
        expect(state.hasResults, isFalse);
        expect(original.calls, hasLength(1));
      }
      expect(tester.takeException(), isNull);
    });
  }
}

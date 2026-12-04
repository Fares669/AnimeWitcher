import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:typed_data';

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/more/presentation/coming_soon_screen.dart';
import 'package:animewitcher/features/more/presentation/more_catalog_card.dart';
import 'package:animewitcher/features/more/presentation/more_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/app_back_button.dart';
import 'package:animewitcher/shared/widgets/catalog_page.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';

const _stock = bool.fromEnvironment('AW_UPCOMING_ABANDON_STOCK');

final class _Guest extends AnimeWitcherAccountController {
  @override
  Future<AnimeWitcherAccountSnapshot> build() async =>
      const AnimeWitcherAccountSnapshot();
}

ResponseBody _json(Object data, {int status = 200}) => ResponseBody.fromString(
  jsonEncode(data),
  status,
  headers: {
    Headers.contentTypeHeader: [Headers.jsonContentType],
  },
);

final class _Browse {
  _Browse(this.options, Future<void>? whenCancelled) {
    // Leave the source byte stream genuine and deterministic. No body bytes
    // reach Dio until the test releases them, even though its headers exist.
    if (whenCancelled != null) {
      unawaited(
        whenCancelled.then((_) {
          cancelled = true;
          finish();
        }),
      );
    }
  }

  final RequestOptions options;
  final _stream = StreamController<Uint8List>();
  final projected = <int>{};
  int bodyBytes = 0;
  int offeredBytes = 0;
  int completeDecodes = 0;
  bool cancelled = false;

  int get page => int.parse(options.uri.queryParameters['page']!);
  bool get listened => _stream.hasListener;

  ResponseBody get response => ResponseBody(
    _stream.stream.map((chunk) {
      bodyBytes += chunk.length;
      return chunk;
    }),
    200,
    headers: {
      Headers.contentTypeHeader: [Headers.jsonContentType],
    },
  );

  void release(String title, {required int count, required int pages}) {
    final bytes = Uint8List.fromList(
      utf8.encode(
        jsonEncode({
          'hits': [
            for (var index = 0; index < count; index++)
              {
                'objectID': '$title-$index',
                'name': '$title $index',
                'story': '<b>وصف</b> محلي &amp; تجريبي',
                'details': {'state': 'لم يتم بثه بعد'},
              },
          ],
          'nbPages': pages,
        }),
      ),
    );
    // Keep this deterministic widget fixture within Dio's small-body path.
    if (bytes.length >= 50 * 1024) throw StateError('unexpected body size');
    offeredBytes = bytes.length;
    if (!_stream.isClosed) _stream.add(bytes);
    finish();
  }

  void finish() {
    if (!_stream.isClosed) unawaited(_stream.close());
  }
}

// Read-only proxy over real JSON-decoded records; `story` is only read at
// the start of the actual native `_mapHit`, not by wire decode or the pager.
final class _Hit extends MapBase<String, dynamic> {
  _Hit(this.fields, this.onProject);

  final Map<String, dynamic> fields;
  final void Function() onProject;

  @override
  dynamic operator [](Object? key) {
    if (key == 'story') onProject();
    return fields[key];
  }

  @override
  void operator []=(String key, dynamic value) =>
      throw UnsupportedError('read-only hit');
  @override
  void clear() => throw UnsupportedError('read-only hit');
  @override
  dynamic remove(Object? key) => throw UnsupportedError('read-only hit');
  @override
  Iterable<String> get keys => fields.keys;
}

final class _ProjectionSpy extends Transformer {
  _ProjectionSpy(this.delegate, this.feed);

  final Transformer delegate;
  final _Feed feed;

  @override
  Future<String> transformRequest(RequestOptions options) =>
      delegate.transformRequest(options);

  @override
  Future<dynamic> transformResponse(
    RequestOptions options,
    ResponseBody responseBody,
  ) async {
    final result = await delegate.transformResponse(options, responseBody);
    final observed = feed.responses[options];
    if (observed == null || result is! Map<String, dynamic>) return result;
    final hits = result['hits'];
    if (hits is List<dynamic>) {
      observed.completeDecodes++;
      result['hits'] = [
        for (var index = 0; index < hits.length; index++)
          _Hit(hits[index] as Map<String, dynamic>, () {
            observed.projected.add(index);
          }),
      ];
    }
    return result;
  }
}

final class _Feed implements HttpClientAdapter {
  final constants = <RequestOptions>[];
  final browses = <RequestOptions>[];
  final responses = Map<RequestOptions, _Browse>.identity();
  final held = <_Browse>[];
  final unexpected = <Uri>[];
  bool failAppend = false;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    await requestStream?.drain<void>();
    final uri = options.uri;
    if (uri.host == 'firestore.googleapis.com' &&
        uri.path.endsWith('/Settings/constants')) {
      constants.add(options);
      return _json(const {
        'fields': {
          'search_settings': {
            'mapValue': {
              'fields': {
                'app_id_v3': {'stringValue': 'AWFIXTURE'},
                'api_key': {'stringValue': 'fixture-search-only'},
                'browse_api_key': {'stringValue': 'fixture-browse-only'},
                'is_search_active': {'booleanValue': true},
              },
            },
          },
        },
      });
    }
    if (uri.host.startsWith('awfixture-') &&
        uri.path == '/1/indexes/series/browse') {
      browses.add(options);
      if (failAppend && uri.queryParameters['page'] == '1') {
        return _json(const {'message': 'offline fixture failure'}, status: 503);
      }
      final observe = _Browse(options, cancelFuture);
      responses[options] = observe;
      held.add(observe);
      return observe.response;
    }
    unexpected.add(uri);
    return _json(const {}, status: 503);
  }

  @override
  void close({bool force = false}) {
    for (final request in held) {
      request.finish();
    }
  }
}

Future<void> _frames(WidgetTester tester) async {
  for (var index = 0; index < 12; index++) {
    await tester.pump(const Duration(milliseconds: 40));
  }
}

void main() {
  testWidgets(
    'real Arabic Upcoming route isolates retired transport from live retry',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final storage = MemoryStorageService();
      final feed = _Feed();
      final dio = Dio()..httpClientAdapter = feed;
      dio.transformer = _ProjectionSpy(dio.transformer, feed);
      addTearDown(() => dio.close(force: true));
      final provider = AnimeWitcherNativeProvider(
        dio,
        SettingsRepository(storage),
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            activeProviderProvider.overrideWithValue(provider),
            animeWitcherAccountControllerProvider.overrideWith(_Guest.new),
            storageServiceProvider.overrideWithValue(storage),
          ],
          child: MaterialApp(
            theme: ThemeData(platform: TargetPlatform.android),
            locale: const Locale('ar'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: const MoreScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final route = find.byType(ComingSoonScreen);
      final entry = find.text('القادم قريبًا').hitTestable();
      expect(route, findsNothing);
      await tester.tap(entry);
      await _frames(tester);
      expect(route, findsOneWidget);
      expect(Directionality.of(tester.element(route)), TextDirection.rtl);
      expect(feed.constants, hasLength(1));
      expect(feed.browses, hasLength(1));
      final retired = feed.held.single;
      expect(retired.page, 0);
      expect(retired.listened, isTrue);
      expect(retired.bodyBytes, 0);
      expect(retired.completeDecodes, 0);

      final firstState = tester.state<State>(route);
      final firstRoute = ModalRoute.of(tester.element(route))!;
      expect(firstRoute.isCurrent, isTrue);
      // A 450 ms Android Material transition can start at the first pumped
      // frame, not at the tap timestamp. Wait for the owning route rather
      // than settling the deliberately held, still-animating shimmer.
      for (
        var index = 0;
        index < 18 && firstRoute.animation!.status != AnimationStatus.completed;
        index++
      ) {
        await tester.pump(const Duration(milliseconds: 40));
      }
      expect(firstRoute.animation!.status, AnimationStatus.completed);
      expect(retired.bodyBytes, 0);
      await tester.tap(find.byType(AppBackButton).hitTestable());
      await tester.pump();
      expect(firstRoute.isCurrent, isFalse, reason: 'Back must pop this route');
      for (var index = 0; index < 18 && firstState.mounted; index++) {
        await tester.pump(const Duration(milliseconds: 40));
      }
      expect(firstState.mounted, isFalse, reason: 'popped state must unmount');
      expect(route, findsNothing);
      expect(find.byType(MoreScreen), findsOneWidget);
      expect(retired.bodyBytes, 0);
      expect(retired.completeDecodes, 0);
      await tester.tap(entry);
      await _frames(tester);
      expect(route, findsOneWidget);
      expect(feed.constants, hasLength(1));
      expect(feed.browses, hasLength(2));
      expect(feed.held, hasLength(2));
      final fresh = feed.held.last;
      expect(fresh.options, isNot(same(retired.options)));
      expect(fresh.options.uri, retired.options.uri);
      expect(fresh.options.uri.queryParameters['hitsPerPage'], '100');
      expect(
        fresh.options.uri.queryParameters['filters'],
        contains('details.state'),
      );
      expect(retired.options.cancelToken?.isCancelled, _stock ? null : true);
      expect(retired.cancelled, !_stock);
      expect(fresh.options.cancelToken?.isCancelled, _stock ? null : false);
      if (!_stock) {
        expect(
          retired.options.cancelToken,
          isNot(same(fresh.options.cancelToken)),
        );
      }
      expect(fresh.bodyBytes, 0);

      // Render the live route first, then release the older response. That
      // response does no UI work even on stock. Independently count bytes
      // actually delivered, successful JSON decodes and native projections.
      fresh.release('Fresh', count: 100, pages: 2);
      await tester.pumpAndSettle();
      expect(fresh.completeDecodes, 1);
      expect(fresh.projected, hasLength(100));
      expect(fresh.bodyBytes, fresh.offeredBytes);
      expect(find.text('Fresh 0').hitTestable(), findsWidgets);
      final topCard = tester.element(find.byType(MoreCatalogCard).first);
      CatalogBody body() =>
          tester.widget<CatalogBody>(find.byType(CatalogBody));
      expect(body().itemCount, 100);

      retired.release('Retired', count: 100, pages: 2);
      await tester.pumpAndSettle();
      expect(retired.offeredBytes, 14602);
      expect(fresh.offeredBytes, 14202);
      expect(retired.bodyBytes, _stock ? retired.offeredBytes : 0);
      expect(retired.completeDecodes, _stock ? 1 : 0);
      expect(retired.projected, hasLength(_stock ? 100 : 0));
      expect(find.text('Retired 0'), findsNothing);
      expect(tester.element(find.byType(MoreCatalogCard).first), same(topCard));
      expect(body().itemCount, 100);
      debugPrint(
        'UPCOMING_ABANDON_PAIR stock=$_stock retired_body=${retired.bodyBytes} '
        'retired_decode=${retired.completeDecodes} '
        'retired_projected=${retired.projected.length} '
        'fresh_body=${fresh.bodyBytes} fresh_decode=${fresh.completeDecodes} '
        'fresh_projected=${fresh.projected.length}',
      );

      final container = ProviderScope.containerOf(tester.element(route));
      container.read(accountDataRevisionProvider.notifier).bump();
      await tester.pumpAndSettle();
      expect(feed.browses, hasLength(2));
      expect(tester.element(find.byType(MoreCatalogCard).first), same(topCard));

      // Same live route still follows offset 100, bounds the four-host retry
      // sequence and retains its cached first 100 items until visible Retry.
      final position = body().scrollController!.position;
      feed.failAppend = true;
      position.jumpTo(position.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(feed.browses.map((r) => r.uri.queryParameters['page']), [
        '0',
        '0',
        '1',
        '1',
        '1',
        '1',
      ]);
      expect(body().itemCount, 100);
      expect(body().footer, CatalogFooter.retry);
      if (!_stock) {
        final failed = feed.browses[2].cancelToken;
        expect(failed, isNotNull);
        expect(failed, isNot(same(fresh.options.cancelToken)));
        expect(failed!.isCancelled, isFalse);
        expect(
          feed.browses.sublist(2).map((r) => r.cancelToken),
          everyElement(same(failed)),
        );
      }
      position.jumpTo(position.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(feed.browses, hasLength(6));
      final retry = find
          .byWidgetPredicate(
            (w) => w is IconButton && w.tooltip == 'إعادة المحاولة',
          )
          .hitTestable();
      expect(retry, findsOneWidget);
      feed.failAppend = false;
      await tester.tap(retry);
      await _frames(tester);
      expect(feed.browses, hasLength(7));
      expect(feed.held, hasLength(3));
      final append = feed.held.last;
      expect(append.page, 1);
      if (!_stock) {
        final retryToken = append.options.cancelToken;
        expect(retryToken, isNotNull);
        expect(retryToken, isNot(same(feed.browses[2].cancelToken)));
        expect(retryToken!.isCancelled, isFalse);
      }
      append.release('Append', count: 12, pages: 2);
      await tester.pumpAndSettle();
      expect(body().itemCount, 112);
      expect(body().footer, CatalogFooter.none);
      expect(append.projected, hasLength(12));
      expect(append.completeDecodes, 1);
      position.jumpTo(position.maxScrollExtent);
      await tester.pumpAndSettle();
      final visible = tester.widgetList<MoreCatalogCard>(
        find.byType(MoreCatalogCard).hitTestable(),
      );
      expect(visible.map((card) => card.item.title), contains('Append 11'));
      expect(
        visible.every((card) => card.item.status == ShowStatus.upcoming),
        isTrue,
      );
      expect(feed.browses, hasLength(7));
      expect(feed.constants, hasLength(1));
      expect(feed.unexpected, isEmpty);
      expect(tester.takeException(), isNull);
      debugPrint(
        'UPCOMING_ABANDON_PAIR_CONTROLS constants=${feed.constants.length} '
        'requests=${feed.browses.map((r) => r.uri.queryParameters['page']).join(',')} '
        'appended=${append.projected.length} live_items=${body().itemCount}',
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}

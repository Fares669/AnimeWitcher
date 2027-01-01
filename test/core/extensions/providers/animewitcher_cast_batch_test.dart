import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/characters/presentation/anime_characters_screen.dart';
import 'package:animewitcher/shared/widgets/catalog_page.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'firestore_wire_fixture.dart';

const _url = 'https://animewitcher.com/watch/example';
const _prefix =
    'projects/animewitcher-1c66d/databases/(default)/documents/';

class _CastFixture {
  _CastFixture({
    int mainCount = 11,
    int supportingCount = 11,
    this.duplicateRefs = false,
  }) : groups = {
         'Main': _ids('m', mainCount),
         'Supporting': _ids('s', supportingCount),
       } {
    dio.interceptors.add(
      InterceptorsWrapper(onRequest: (request, handler) async {
        requests.add(request);
        // Ensure overlapping calls share the same in-flight request.
        await Future<void>.delayed(Duration.zero);
        final path = request.uri.path;
        var status = 200;
        dynamic result;
        if (path.endsWith(':runQuery')) {
          final query = request.data['structuredQuery'] as Map;
          final role = query['where']['fieldFilter']['value']['stringValue'];
          final boundary =
              query['startAt']?['values']?[0]?['referenceValue'] as String?;
          if (denyReferences || (failNextPage && boundary != null)) {
            status = 403;
            result = {'error': {'code': 403}};
          } else {
            final ids = (groups[role] ?? const <String>[])
                .where((id) => boundary == null ||
                    id.compareTo(boundary.split('/').last) > 0)
                .take(query['limit'] as int? ?? 10000)
                .toList();
            result = [
              for (final id in ids)
                {
                  'document': {
                    'name': '${_prefix}anime_list/example/characters/$id',
                    'fields': {
                      'role': {'stringValue': role},
                    },
                  },
                },
              if (duplicateRefs && boundary == null && ids.isNotEmpty)
                {
                  'document': {
                    'name':
                        '${_prefix}anime_list/example/characters/${ids.first}',
                  },
                },
            ];
          }
        } else if (path.endsWith(':batchGet')) {
          final names = (request.data['documents'] as List).cast<String>();
          if (unsupportedBatch) {
            status = 405;
            result = {'error': {'code': 405}};
          } else if (batchError) {
            status = 503;
            result = {'error': {'code': 503}};
          } else {
            // Firestore does not promise response rows in request order.
            result = [
              for (final name in names.reversed)
                if (missing.contains(name.split('/').last))
                  {'missing': name}
                else
                  {'found': _document(name.split('/').last)},
            ];
            if (omitLastBatchRow && (result as List).isNotEmpty) {
              (result as List).removeLast();
            }
          }
        } else if (path.contains('/characters_list/')) {
          final id = path.split('/').last;
          if (denyDirect) {
            status = 403;
            result = {'error': {'code': 403}};
          } else if (missing.contains(id)) {
            status = 404;
            result = {'error': {'code': 404}};
          } else {
            result = _document(id);
          }
        } else {
          throw StateError('Unexpected fixture endpoint');
        }
        handler.resolve(Response<dynamic>(
          requestOptions: request,
          data: result,
          statusCode: status,
        ));
      }),
    );
  }

  static List<String> _ids(String prefix, int count) => [
    for (var i = 0; i < count; i++)
      '$prefix${i.toString().padLeft(3, '0')}',
  ];

  final Map<String, List<String>> groups;
  final dio = Dio();
  final requests = <RequestOptions>[];
  final missing = <String>{};
  late final provider =
      AnimeWitcherNativeProvider(dio, SettingsRepository(StorageService()));
  final bool duplicateRefs;
  bool unsupportedBatch = false;
  bool denyDirect = false;
  bool denyReferences = false;
  bool batchError = false;
  bool omitLastBatchRow = false;
  bool failNextPage = false;

  List<RequestOptions> get batches =>
      requests.where((r) => r.uri.path.endsWith(':batchGet')).toList();
  List<RequestOptions> get refs =>
      requests.where((r) => r.uri.path.endsWith(':runQuery')).toList();
  List<RequestOptions> get directs =>
      requests.where((r) => r.uri.path.contains('/characters_list/')).toList();

  Map<String, dynamic> _document(String id) => {
    'name': '${_prefix}characters_list/$id',
    'fields': {
      'likes': {'integerValue': id.substring(1)},
      'data': {
        'mapValue': {
          'fields': {
            'name': {'stringValue': 'Character $id'},
          },
        },
      },
    },
  };
}

List<String?> _actorIds(List<Actor> actors) => [
  for (final actor in actors) actor.id,
];

void main() {
  test('streamed cast rows cache checked relations and summaries without fan-out', () async {
    final adapter = FirestoreWireAdapter((request) {
      if (request.path.endsWith(':runQuery')) {
        final query = request.data['structuredQuery'] as Map;
        final role = query['where']['fieldFilter']['value']['stringValue'];
        return firestoreNdjson([
          if (role == 'Main')
            for (final id in ['m000', 'm001'])
              {'document': {'name': '${_prefix}anime_list/example/characters/$id'}},
          {'readTime': '2026-12-29T20:00:00Z'},
        ]);
      }
      expect(request.path, endsWith(':batchGet'));
      expect(
        request.data['documents'],
        ['${_prefix}characters_list/m000', '${_prefix}characters_list/m001'],
      );
      return firestoreNdjson([
        {'missing': '${_prefix}characters_list/m001'},
        {
          'found': {
            'name': '${_prefix}characters_list/m000',
            'fields': {'name': {'stringValue': 'Main character'}},
          },
        },
      ]);
    });
    final dio = Dio()..httpClientAdapter = adapter;
    addTearDown(dio.close);
    final provider = AnimeWitcherNativeProvider(
      dio,
      SettingsRepository(StorageService()),
    );
    expect(_actorIds(await provider.getCast(_url)), ['m000']);
    expect(_actorIds(await provider.getCast(_url)), ['m000']);
    expect(adapter.requests, hasLength(3));
  });

  test('a denied cast batch does not fall back to direct character reads', () async {
    final adapter = FirestoreWireAdapter((request) {
      if (request.path.endsWith(':runQuery')) {
        final query = request.data['structuredQuery'] as Map;
        final role = query['where']['fieldFilter']['value']['stringValue'];
        return firestoreNdjson([
          if (role == 'Main')
            {'document': {'name': '${_prefix}anime_list/example/characters/m000'}},
          {'readTime': '2026-12-29T20:00:00Z'},
        ]);
      }
      expect(request.path, endsWith(':batchGet'));
      return firestoreNdjson([
        {'error': {'code': 403, 'status': 'PERMISSION_DENIED'}},
      ], status: 403);
    });
    final dio = Dio()..httpClientAdapter = adapter;
    addTearDown(dio.close);
    final provider = AnimeWitcherNativeProvider(
      dio,
      SettingsRepository(StorageService()),
    );
    await expectLater(provider.getCast(_url), throwsA(isA<DioException>()));
    expect(adapter.requests, hasLength(3));
  });

  test('22 reference strip uses at most three requests, then no warm reads', () async {
    final fixture = _CastFixture();
    final characters = await fixture.provider.getCast(_url);
    expect(characters, hasLength(22));
    expect(characters.first.id, 'm010');
    expect(characters[11].id, 's010');
    expect(characters.first.role, 'شخصية رئيسية');
    expect(characters[11].role, 'شخصية ثانوية');
    expect(fixture.requests, hasLength(3));
    expect(fixture.refs, hasLength(2));
    expect(fixture.batches, hasLength(1));
    expect(fixture.directs, isEmpty);
    final batch = fixture.batches.single.data as Map;
    expect(batch['documents'], hasLength(22));
    final fields = batch['mask']['fieldPaths'] as List;
    expect(fields, containsAll(['data.name', 'data.images', 'likes']));
    expect(fields, isNot(contains('data')));
    expect(fields, isNot(contains('data.voices')));
    expect(
      fixture.provider.cachedAnimeCharacterPreview('example', role: 'Main'),
      hasLength(11),
    );
    final warm = await fixture.provider.getCast(_url);
    expect(_actorIds(warm), _actorIds(characters));
    expect(fixture.requests, hasLength(3));
  });

  test('in-flight strip reads deduplicate references and character batches', () async {
    final fixture = _CastFixture();
    final both = await Future.wait([
      fixture.provider.getCast(_url),
      fixture.provider.getCast(_url),
    ]);
    expect(_actorIds(both.first), _actorIds(both.last));
    expect(fixture.requests, hasLength(3));
  });

  test('duplicate references share one summary, explicit missing rows stay missing', () async {
    final fixture = _CastFixture(duplicateRefs: true)
      ..missing.add('s004');
    final characters = await fixture.provider.getCast(_url);
    expect(characters, hasLength(21));
    expect(_actorIds(characters).toSet(), hasLength(21));
    expect(_actorIds(characters), isNot(contains('s004')));
    expect(fixture.batches.single.data['documents'], hasLength(22));
    await fixture.provider.getCast(_url);
    expect(fixture.requests, hasLength(3));
  });

  test('batch rejection falls back only to known direct documents', () async {
    final fixture = _CastFixture(mainCount: 2, supportingCount: 1)
      ..unsupportedBatch = true
      ..missing.add('m001');
    final cast = await fixture.provider.getCast(_url);
    expect(_actorIds(cast), ['m000', 's000']);
    expect(fixture.refs, hasLength(2));
    expect(fixture.batches, hasLength(1));
    expect(fixture.directs, hasLength(3));
    final warm = await fixture.provider.getCast(_url);
    expect(_actorIds(warm), _actorIds(cast));
    expect(fixture.directs, hasLength(3));
  });

  test('denial and transient failures are not cached as missing summaries', () async {
    final fixture = _CastFixture(mainCount: 1, supportingCount: 0)
      ..unsupportedBatch = true
      ..denyDirect = true;
    await expectLater(fixture.provider.getCast(_url), throwsStateError);
    fixture.unsupportedBatch = false;
    fixture.denyDirect = false;
    expect(await fixture.provider.getCast(_url), hasLength(1));
    expect(fixture.batches, hasLength(2));

    final transient = _CastFixture(mainCount: 1, supportingCount: 0)
      ..batchError = true;
    await expectLater(transient.provider.getCast(_url), throwsStateError);
    expect(transient.directs, isEmpty);
    transient.batchError = false;
    expect(await transient.provider.getCast(_url), hasLength(1));
  });

  test('missing batch response member is an error, not negative cache', () async {
    final fixture = _CastFixture(mainCount: 2, supportingCount: 0)
      ..omitLastBatchRow = true;
    await expectLater(fixture.provider.getCast(_url), throwsFormatException);
    expect(fixture.directs, isEmpty);
    fixture.omitLastBatchRow = false;
    expect(await fixture.provider.getCast(_url), hasLength(2));
    expect(fixture.batches, hasLength(2));
  });

  test('reference failures are retried rather than cached as an empty strip', () async {
    final fixture = _CastFixture(mainCount: 2, supportingCount: 0)
      ..denyReferences = true;
    await expectLater(fixture.provider.getCast(_url), throwsStateError);
    expect(fixture.batches, isEmpty);
    fixture.denyReferences = false;
    expect(await fixture.provider.getCast(_url), hasLength(2));
    expect(fixture.refs, hasLength(4));
  });

  test('More uses 24 native role references and the raw last-document cursor', () async {
    final fixture = _CastFixture(mainCount: 1, supportingCount: 28)
      ..missing.add('s023');
    await fixture.provider.getCast(_url);
    final first = await fixture.provider.getAnimeCharacterPage(
      'example', role: 'Supporting',
    );
    expect(first.items, hasLength(23));
    expect(first.hasMore, isTrue);
    expect(fixture.refs.last.data['structuredQuery']['limit'], 24);
    expect(fixture.batches.last.data['documents'], hasLength(13));
    expect(fixture.refs.last.data['structuredQuery']['startAt'], isNull);

    fixture.failNextPage = true;
    await expectLater(
      fixture.provider.getAnimeCharacterPage(
        'example', role: 'Supporting', cursor: first.cursor,
      ), throwsStateError,
    );
    fixture.failNextPage = false;
    final next = await fixture.provider.getAnimeCharacterPage(
      'example', role: 'Supporting', cursor: first.cursor,
    );
    final query = fixture.refs.last.data['structuredQuery'] as Map;
    expect(query['startAt']['before'], false);
    expect(
      query['startAt']['values'][0]['referenceValue'],
      '${_prefix}anime_list/example/characters/s023',
    );
    expect(query['limit'], 24);
    expect(next.hasMore, isFalse);
    expect(_actorIds(next.items), ['s027', 's026', 's025', 's024']);
    expect(_actorIds([...first.items, ...next.items]).toSet(), hasLength(27));
    await expectLater(
      fixture.provider.getAnimeCharacterPage(
        'other-anime', role: 'Supporting', cursor: first.cursor,
      ), throwsArgumentError,
    );
  });

  testWidgets('More keeps the earlier page when the next page fails', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final fixture = _CastFixture(mainCount: 0, supportingCount: 28);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          activeProviderProvider.overrideWithValue(fixture.provider),
        ],
        child: const MaterialApp(
          home: AnimeCharactersScreen(
            animeId: 'example',
            characterType: 'Supporting',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    CatalogBody body() => tester.widget<CatalogBody>(find.byType(CatalogBody));
    expect(body().itemCount, 24);
    expect(body().footer, CatalogFooter.continuation);
    fixture.failNextPage = true;

    final scroll = body().scrollController!;
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pumpAndSettle();
    // Scrolling automatically loads a near-end page; a visible button also
    // supports keyboard/TV focus and direct programmatic navigation.
    if (fixture.refs.length == 1) {
      await tester.tap(
        find.byKey(const ValueKey('cast-load-more')).hitTestable(),
      );
      await tester.pumpAndSettle();
    }
    expect(body().itemCount, 24);
    expect(body().footer, CatalogFooter.retry);
    expect(fixture.refs, hasLength(2));

    fixture.failNextPage = false;
    await tester.tap(find.byIcon(Icons.refresh_rounded).hitTestable());
    await tester.pumpAndSettle();
    expect(body().itemCount, 28);
    expect(body().footer, CatalogFooter.none);
    expect(fixture.refs, hasLength(3));
    expect(tester.takeException(), isNull);
  });
}

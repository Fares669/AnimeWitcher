import 'dart:convert';
import 'dart:io';

import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/account/animewitcher_sync_ids.dart';
import 'package:animewitcher/core/account/firestore_rest_client.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/features/library/domain/custom_library_list.dart';
import 'package:animewitcher/features/library/presentation/custom_lists_provider.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';

import '../../support/memory_storage_service.dart';

final class _MemorySecureStorage extends SecureTokenStorage {
  _MemorySecureStorage() : super(MemoryStorageService());

  final Map<String, String> values = <String, String>{};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }
}

final class _Storage extends MemoryStorageService {
  @override
  String? getString(String key) => settings[key] as String?;

  @override
  Future<void> setString(String key, String? value) async {
    if (value == null) {
      settings.remove(key);
    } else {
      settings[key] = value;
    }
  }
}

Future<AnimeWitcherAccountService> _signedInService(Dio dio) async {
  final storage = _Storage();
  final secure = _MemorySecureStorage();
  final session = AnimeWitcherSession(
    uid: 'uid-1',
    idToken: 'valid-id-token',
    refreshToken: 'refresh-1',
    expiresAt: DateTime.now().add(const Duration(hours: 1)),
    signInMethod: AnimeWitcherSignInMethod.email,
    email: 'viewer@example.invalid',
  );
  const profile = AnimeWitcherProfile(
    documentId: 'user-doc-42',
    uid: 'uid-1',
    signInMethod: AnimeWitcherSignInMethod.email,
    email: 'viewer@example.invalid',
    userName: 'Viewer',
  );
  await secure.write(
    'animewitcher_account_session_v1',
    jsonEncode(session.toJson()),
  );
  await secure.write(
    'animewitcher_account_profile_v1',
    jsonEncode(profile.toJson()),
  );
  final service = AnimeWitcherAccountService(
    storage: storage,
    secureStorage: secure,
    firestore: FirestoreRestClient(dio: dio),
  );
  await service.restoreCachedSession();
  return service;
}

const _c61ListCount = 10;
const _c61TitleCount = 120;
const _c61Collection = 'users/user-doc-42/custom_lists';

String _c61ListId(int list) => 'list-${list.toString().padLeft(2, '0')}';
String _c61ListName(int list) => 'List ${(_c61ListCount - list).toString().padLeft(2, '0')}';
String _c61TitleId(int list, int title) => 'anime-$list-${title.toString().padLeft(3, '0')}';
String _c61Hash(String value) => sha256.convert(utf8.encode(value)).toString();

Map<String, dynamic> _c61Document(String path, Map<String, dynamic> fields) => {
  'name': 'projects/animewitcher-1c66d/databases/(default)/documents/$path',
  'fields': FirestoreValueCodec.encodeFields(fields),
};

Map<String, dynamic> _c61TitleFields(int list, int title, int round) => {
  if (title % 11 != 0) 'name': ' Title $list/$title${title == 1 ? ' rev$round' : ''} ',
  'poster_uri': title % 13 == 0
      ? 'https://user@artwork.invalid/$list/$title.jpg'
      : ' https://artwork.invalid/$list/$title.jpg ',
  'year': title.isEven ? 'released ${2000 + title % 26}' : 'unknown',
  // Deliberately tie adjacent rows so ID order, not arrival order, wins.
  'created_at': DateTime.utc(2026, 1, 1).add(Duration(minutes: title ~/ 3)),
  'extra': 'discarded private fixture data',
};

MultimediaItem? _c61OldProjection(String id, Object? name, Object? poster, int? year) {
  // The exact original scalar-to-card call. This oracle stays outside the
  // measured region, so it cannot contribute to the constructor counters.
  final trimmedId = id.trim();
  if (trimmedId.isEmpty) return null;
  final rawName = name?.toString().trim() ?? '';
  return customListTitleSnapshot(MultimediaItem(
    title: rawName.isEmpty ? trimmedId : rawName,
    url: AnimeWitcherSyncIds.mainUrl(trimmedId),
    posterUrl: poster?.toString().trim() ?? '',
    contentType: MultimediaContentType.anime,
    provider: AnimeWitcherAccountService.animeWitcherProvider,
    year: year,
  ));
}

List<CustomLibraryList> _c61Expected(int round) {
  final titles = List<int>.generate(_c61TitleCount, (i) => i)
    ..sort((a, b) {
      final date = (b ~/ 3).compareTo(a ~/ 3);
      return date == 0 ? a.compareTo(b) : date;
    });
  return [
    for (var list = _c61ListCount - 1; list >= 0; list--)
      CustomLibraryList(
        id: _c61ListId(list),
        name: _c61ListName(list),
        description: 'Notes $list',
        cover: CustomListCover.preset(list),
        items: [
          for (final title in titles)
            _c61OldProjection(
              _c61TitleId(list, title),
              _c61TitleFields(list, title, round)['name'],
              _c61TitleFields(list, title, round)['poster_uri'],
              title.isEven ? 2000 + title % 26 : null,
            )!,
        ],
      ),
  ];
}

String _c61Wire(List<CustomLibraryList> lists) => jsonEncode({
  'version': 1,
  'lists': [for (final list in lists) list.toJson()],
});

String _c61Cards(List<CustomLibraryList> lists) => jsonEncode([
  for (final list in lists) [for (final card in list.items) card.toJson()],
]);

void _c61Reject(RequestOptions options, RequestInterceptorHandler handler, int status) {
  handler.reject(DioException(
    requestOptions: options,
    type: DioExceptionType.badResponse,
    response: Response<dynamic>(
      requestOptions: options,
      statusCode: status,
      data: {'error': {'status': status == 403 ? 'PERMISSION_DENIED' : 'NOT_FOUND'}},
    ),
  ));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('native custom lists refresh projects each remote title once and preserves owner mirror', () async {
    final directory = await Directory.systemTemp.createTemp('aw-c61-custom-list-');
    Hive.init(directory.path);
    addTearDown(() async {
      await Hive.close();
      await directory.delete(recursive: true);
    });
    var box = await Hive.openBox<dynamic>('c61-custom-list-mirror');
    final reads = <String>[];
    final writes = <String>[];
    final store = CustomLibraryListStore(
      readText: (key) {
        reads.add(key);
        return box.get(key) as String?;
      },
      writeText: (key, value) async {
        writes.add(key);
        await box.put(key, value);
      },
    );
    final ownerA = CustomLibraryScope.native(uid: 'uid-1');
    final ownerB = CustomLibraryScope.native(uid: 'owner-b');
    final other = _c61Wire([CustomLibraryList(id: 'private-b', name: 'Owner B', description: '')]);
    await box.put(ownerB.storageKey, other);
    expect(ownerA.storageKey, isNot(ownerB.storageKey));
    // Populate the previous owner mirror before the first remote refresh,
    // as a returning user would see the cached lists on launch.
    final expected = [_c61Expected(0), _c61Expected(1)];
    final expectedWires = [for (final cards in expected) _c61Wire(cards)];
    final expectedCards = [for (final cards in expected) _c61Cards(cards)];
    await box.put(ownerA.storageKey, expectedWires.first);
    await box.close();
    box = await Hive.openBox<dynamic>('c61-custom-list-mirror');
    expect(_c61Wire(store.read(ownerA)), expectedWires.first);
    reads.clear();

    var round = 0;
    final requests = <String>[];
    final dio = Dio();
    addTearDown(() => dio.close(force: true));
    dio.interceptors.add(InterceptorsWrapper(onRequest: (options, handler) {
      expect(options.method, 'GET');
      expect(options.headers['Authorization'], 'Bearer valid-id-token');
      expect(options.queryParameters['pageSize'], 100);
      final path = options.path.split('/documents/').last;
      final page = options.queryParameters['pageToken'];
      requests.add('$path|${page ?? ''}');
      if (path == _c61Collection) {
        expect(page, isNull);
        handler.resolve(Response<dynamic>(
          requestOptions: options,
          statusCode: 200,
          data: {'documents': [
            for (var list = 0; list < _c61ListCount; list++)
              _c61Document('$path/${_c61ListId(list)}', {
                'name': ' ${_c61ListName(list)} ',
                'description': ' Notes $list ',
                'cover': {'style': list},
              }),
          ]},
        ));
        return;
      }
      final matching = [for (var list = 0; list < _c61ListCount; list++)
        if (path == '$_c61Collection/${_c61ListId(list)}/anime') list];
      expect(matching, hasLength(1), reason: 'unexpected request: $path');
      final list = matching.single;
      expect(page == null || page == 'next-$list', isTrue);
      final start = page == null ? 0 : 100;
      final end = page == null ? 100 : _c61TitleCount;
      handler.resolve(Response<dynamic>(
        requestOptions: options,
        statusCode: 200,
        data: {
          'documents': [
            for (var title = start; title < end; title++)
              _c61Document('$path/${_c61TitleId(list, title)}', _c61TitleFields(list, title, round)),
          ],
          if (page == null) 'nextPageToken': 'next-$list',
        },
      ));
    }));
    final service = await _signedInService(dio);
    expect(service.accountUid, 'uid-1');
    expect(requests, isEmpty);
    final expectedRequests = <String>['$_c61Collection|',
      for (var list = 0; list < _c61ListCount; list++) ...[
        '$_c61Collection/${_c61ListId(list)}/anime|',
        '$_c61Collection/${_c61ListId(list)}/anime|next-$list',
      ],
    ]..sort();
    final requestDigests = <String>[];
    final wireDigests = <String>[];
    final cardDigests = <String>[];

    // C61_REMOTE_CUSTOM_LIST_TRACE_BEGIN
    for (round = 0; round < expected.length; round++) {
      requests.clear();
      final lists = await service.loadCustomLists();
      expect(lists, hasLength(_c61ListCount));
      expect(lists.every((list) => list.items.length == _c61TitleCount), isTrue);
      expect(requests, hasLength(21));
      final sortedRequests = [...requests]..sort();
      expect(sortedRequests, expectedRequests);
      requestDigests.add(_c61Hash(jsonEncode(sortedRequests)));
      final cardWire = _c61Cards(lists);
      expect(cardWire, expectedCards[round]);
      cardDigests.add(_c61Hash(cardWire));
      await store.write(ownerA, lists);
      final wire = box.get(ownerA.storageKey) as String;
      expect(wire, expectedWires[round]);
      wireDigests.add(_c61Hash(wire));
      expect(box.get(ownerB.storageKey), other);
      await box.close();
      box = await Hive.openBox<dynamic>('c61-custom-list-mirror');
      expect(_c61Wire(store.read(ownerA)), wire);
      expect(box.get(ownerB.storageKey), other);
    }
    // C61_REMOTE_CUSTOM_LIST_TRACE_END

    expect(writes, [ownerA.storageKey, ownerA.storageKey]);
    expect(reads, [ownerA.storageKey, ownerA.storageKey]);
    expect(wireDigests.toSet(), hasLength(2));
    expect(cardDigests.toSet(), hasLength(2));
    expect(requestDigests.toSet(), hasLength(1));
    expect(_c61Wire(store.read(ownerB)), other);
    debugPrint('C61_REMOTE_CUSTOM_LIST_WIRE rounds=2 lists=10 titles=1200 gets=42 '
      'reads=2 writes=2 requestsSha=${_c61Hash(jsonEncode(requestDigests))} '
      'cardsSha=${_c61Hash(jsonEncode(cardDigests))} '
      'wireSha=${_c61Hash(jsonEncode(wireDigests))} otherSha=${_c61Hash(other)}');
  });

  test('native custom list remote projection keeps legacy fields, dedupe, errors and empty pages', () async {
    final rows = <({String id, Object? title, Object? poster, Object? year, int timestamp})>[
      (id: 'dup', title: ' newest ', poster: 'https://image.invalid/new.jpg', year: '1999', timestamp: 8),
      (id: 'dup', title: 'older ignored', poster: 'https://image.invalid/old.jpg', year: 2000, timestamp: 1),
      (id: 'unicode-عربي', title: null, poster: 'https://user@image.invalid/bad.jpg', year: 'not a year', timestamp: 7),
      (id: 'percent%2F', title: '', poster: 'file:///not-public.png', year: '2020?', timestamp: 7),
      (id: 'back\\slash', title: 'invalid path', poster: 'https://image.invalid/a.jpg', year: 2023, timestamp: 6),
      (id: '.', title: 'dot', poster: 'https://image.invalid/a.jpg', year: 2004, timestamp: 6),
      (id: '..', title: 'dot-dot', poster: '', year: 2005, timestamp: 6),
      (id: 'with space', title: 45, poster: 'https://image.invalid/a%invalid.jpg', year: ' 2018 ', timestamp: 5),
      (id: 'z-last', title: ' Z ', poster: null, year: '1900 / 2000', timestamp: 4),
      (id: 'a-first', title: ' A ', poster: 'http://image.invalid/a.jpg', year: 1997, timestamp: 4),
      (id: 'query?#', title: 'literal separators', poster: FirestoreReference('anime_list/ref'), year: {'bad': 'year'}, timestamp: 3),
      (id: '', title: 'missing id', poster: null, year: null, timestamp: 2),
    ];
    final sorted = [...rows]..sort((a, b) {
      final date = b.timestamp.compareTo(a.timestamp);
      return date == 0 ? a.id.compareTo(b.id) : date;
    });
    final seen = <String>{};
    final projected = <MultimediaItem>[];
    for (final row in sorted) {
      final yearMatch = RegExp(r'\b(?:19|20)\d{2}\b').firstMatch(row.year?.toString() ?? '');
      final card = _c61OldProjection(row.id, row.title, row.poster,
        yearMatch == null ? null : int.tryParse(yearMatch.group(0)!));
      if (card != null && seen.add(card.url)) projected.add(card);
    }
    expect(projected.map((item) => item.title), containsAllInOrder(['newest', 'percent%2F', 'unicode-عربي', '45', 'A', 'Z', 'literal separators']));
    final requests = <String>[];
    var denied = false;
    final dio = Dio();
    addTearDown(() => dio.close(force: true));
    dio.interceptors.add(InterceptorsWrapper(onRequest: (options, handler) {
      final path = options.path.split('/documents/').last;
      requests.add(path);
      if (denied) {
        expect(path, _c61Collection);
        _c61Reject(options, handler, 403);
        return;
      }
      if (path == _c61Collection) {
        handler.resolve(Response<dynamic>(requestOptions: options, statusCode: 200, data: {'documents': [
          _c61Document('$path/list-edge', {'name': ' z-edged ', 'description': ' Notes ', 'cover': {'style': 3}}),
          _c61Document('$path/list-empty', {'name': ' A-empty'}),
          _c61Document('$path/list-deleting', {'name': 'Deleting', 'deleting': true}),
          _c61Document('$path/list-blank', {'name': '   '}),
          _c61Document('$path/list-overlong', {'name': List.filled(81, 'x').join()}),
        ]}));
        return;
      }
      if (path == '$_c61Collection/list-empty/anime') {
        _c61Reject(options, handler, 404);
        return;
      }
      expect(path, '$_c61Collection/list-edge/anime');
      handler.resolve(Response<dynamic>(requestOptions: options, statusCode: 200, data: {'documents': [
        for (final row in rows.reversed)
          _c61Document('$path/${row.id}', {
            'name': row.title, 'poster_uri': row.poster, 'year': row.year,
            'created_at': DateTime.utc(2026, 1, 1).add(Duration(minutes: row.timestamp)),
          }),
        <String, dynamic>{'fields': <String, dynamic>{}},
      ]}));
    }));
    final service = await _signedInService(dio);
    final lists = await service.loadCustomLists();
    expect(requests.toSet(), {_c61Collection, '$_c61Collection/list-edge/anime', '$_c61Collection/list-empty/anime'});
    expect(requests, hasLength(3));
    expect(lists.map((list) => list.id), ['list-empty', 'list-edge']);
    expect(lists.first.items, isEmpty);
    expect(lists.last.cover, CustomListCover.preset(3));
    expect(lists.last.description, 'Notes');
    expect(_c61Cards(lists), _c61Cards([
      CustomLibraryList(id: 'list-empty', name: 'A-empty', description: ''),
      CustomLibraryList(id: 'list-edge', name: 'z-edged', description: 'Notes', items: projected),
    ]));
    expect(lists.last.items.first.title, 'newest');
    expect(lists.last.items.first.year, 1999);
    denied = true;
    requests.clear();
    await expectLater(service.loadCustomLists(), throwsA(isA<AnimeWitcherAccountException>()
      .having((error) => error.code, 'code', 'permission-denied')));
    expect(requests, [_c61Collection]);
    denied = false;
    requests.clear();
    final recovered = await service.loadCustomLists();
    expect(_c61Wire(recovered), _c61Wire(lists));
    expect(requests, hasLength(3));
    await service.signOut();
    requests.clear();
    expect(await service.loadCustomLists(), isEmpty);
    expect(requests, isEmpty);
  });

  test('custom lists sync uses AnimeWitcher Android v1.5.1 Firestore protocol', () async {
    final requests = <RequestOptions>[];
    final dio = Dio();
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          requests.add(options);
          if (options.method == 'GET' &&
              options.path.endsWith(
                '/documents/users/user-doc-42/custom_lists',
              )) {
            handler.resolve(
              Response<dynamic>(
                requestOptions: options,
                statusCode: 200,
                data: <String, dynamic>{
                  'documents': <Map<String, dynamic>>[
                    <String, dynamic>{
                      'name':
                          'projects/animewitcher-1c66d/databases/(default)'
                          '/documents/users/user-doc-42/custom_lists/list-b',
                      'fields': <String, dynamic>{
                        'name': <String, dynamic>{'stringValue': 'Zeta'},
                        'description': <String, dynamic>{'stringValue': 'Desc'},
                        'cover': <String, dynamic>{
                          'mapValue': <String, dynamic>{
                            'fields': <String, dynamic>{
                              'style': <String, dynamic>{'integerValue': '17'},
                            },
                          },
                        },
                      },
                    },
                    <String, dynamic>{
                      'name':
                          'projects/animewitcher-1c66d/databases/(default)'
                          '/documents/users/user-doc-42/custom_lists/list-a',
                      'fields': <String, dynamic>{
                        'name': <String, dynamic>{'stringValue': 'alpha'},
                        'description': <String, dynamic>{'stringValue': ''},
                        'cover': <String, dynamic>{
                          'mapValue': <String, dynamic>{
                            'fields': <String, dynamic>{
                              'anime_id': <String, dynamic>{
                                'stringValue': 'frieren',
                              },
                              'poster_uri': <String, dynamic>{
                                'stringValue':
                                    'https://cdn.invalid/frieren.jpg',
                              },
                            },
                          },
                        },
                      },
                    },
                    <String, dynamic>{
                      'name':
                          'projects/animewitcher-1c66d/databases/(default)'
                          '/documents/users/user-doc-42/custom_lists/list-del',
                      'fields': <String, dynamic>{
                        'name': <String, dynamic>{'stringValue': 'Deleted'},
                        'deleting': <String, dynamic>{'booleanValue': true},
                      },
                    },
                  ],
                },
              ),
            );
            return;
          }
          if (options.method == 'GET' &&
              options.path.endsWith(
                '/documents/users/user-doc-42/custom_lists/list-a/anime',
              )) {
            handler.resolve(
              Response<dynamic>(
                requestOptions: options,
                statusCode: 200,
                data: <String, dynamic>{
                  'documents': <Map<String, dynamic>>[
                    <String, dynamic>{
                      'name':
                          'projects/animewitcher-1c66d/databases/(default)'
                          '/documents/users/user-doc-42/custom_lists/list-a/anime/frieren',
                      'fields': <String, dynamic>{
                        'name': <String, dynamic>{'stringValue': 'Frieren'},
                        'year': <String, dynamic>{'stringValue': '2023'},
                        'poster_uri': <String, dynamic>{
                          'stringValue': 'https://cdn.invalid/frieren.jpg',
                        },
                        'created_at': <String, dynamic>{
                          'timestampValue': '2026-04-01T00:00:00Z',
                        },
                      },
                    },
                  ],
                },
              ),
            );
            return;
          }
          if (options.method == 'GET' && options.path.endsWith('/anime')) {
            handler.resolve(
              Response<dynamic>(
                requestOptions: options,
                statusCode: 200,
                data: const <String, dynamic>{},
              ),
            );
            return;
          }
          handler.resolve(
            Response<dynamic>(
              requestOptions: options,
              statusCode: 200,
              data: const <String, dynamic>{},
            ),
          );
        },
      ),
    );
    addTearDown(() => dio.close(force: true));

    final service = await _signedInService(dio);

    // 1. Load skips deleting: true and sorts case-insensitively by name.
    final loaded = await service.loadCustomLists();
    expect(loaded.map((l) => l.id), ['list-a', 'list-b']);
    expect(loaded.first.cover.isPoster, isTrue);
    expect(loaded.first.cover.animeId, 'frieren');
    expect(loaded.first.items.single.title, 'Frieren');
    expect(loaded.first.items.single.year, 2023);
    expect(loaded.last.cover, CustomListCover.preset(17));

    // 2. Create writes name, description, cover, and serverTimestamp created_at.
    requests.clear();
    await service.createRemoteCustomList(
      CustomLibraryList(
        id: 'new-list',
        name: 'My Action',
        description: 'Top picks',
        cover: CustomListCover.preset(2),
      ),
    );
    expect(requests.single.method, 'POST');
    expect(requests.single.path, endsWith('/documents:commit'));
    final createWrite =
        ((requests.single.data as Map)['writes'] as List).single as Map;
    final createUpdate = createWrite['update'] as Map;
    expect(
      createUpdate['name'],
      endsWith('/users/user-doc-42/custom_lists/new-list'),
    );
    expect(createWrite['updateTransforms'], <Map<String, dynamic>>[
      <String, dynamic>{
        'fieldPath': 'created_at',
        'setToServerValue': 'REQUEST_TIME',
      },
    ]);

    // 3. Add anime writes users/{docId}/custom_lists/{listId}/anime/{animeId}.
    requests.clear();
    await service.addRemoteCustomListAnime(
      'new-list',
      MultimediaItem(
        title: 'Frieren',
        url: 'https://animewitcher.com/watch/frieren',
        posterUrl: 'https://cdn.invalid/frieren.jpg',
        provider: AnimeWitcherAccountService.animeWitcherProvider,
        contentType: MultimediaContentType.anime,
        year: 2023,
      ),
    );
    final addWrite =
        ((requests.single.data as Map)['writes'] as List).single as Map;
    final addUpdate = addWrite['update'] as Map;
    expect(
      addUpdate['name'],
      endsWith('/users/user-doc-42/custom_lists/new-list/anime/frieren'),
    );

    // Existing-list edits are intentionally separate, including the wire
    // update masks and document body. The create request above is unchanged.
    requests.clear();
    await service.updateRemoteCustomList(
      'list-a',
      name: 'Renamed list',
      description: '',
    );
    await service.updateRemoteCustomListCover(
      'list-a',
      CustomListCover.preset(2),
    );
    expect(requests.map((r) => r.method), ['PATCH', 'PATCH']);
    for (final request in requests) {
      expect(request.path, endsWith('/users/user-doc-42/custom_lists/list-a'));
      expect(request.queryParameters['currentDocument.exists'], isTrue);
    }
    expect(requests[0].queryParameters['updateMask.fieldPaths'], [
      'description',
      'name',
    ]);
    expect(requests[0].data, {
      'fields': {
        'name': {'stringValue': 'Renamed list'},
        'description': {'stringValue': ''},
      },
    });
    expect(requests[1].queryParameters['updateMask.fieldPaths'], ['cover']);
    expect(requests[1].data, {
      'fields': {
        'cover': {
          'mapValue': {
            'fields': {
              'style': {'integerValue': '2'},
            },
          },
        },
      },
    });

    // 4. Remove anime with poster cover resets cover to style 0 before delete.
    requests.clear();
    await service.removeRemoteCustomListAnime(
      'list-a',
      'frieren',
      resetCoverToDefault: true,
    );
    expect(requests.map((r) => r.method), ['PATCH', 'DELETE']);
    expect(
      requests.first.path,
      endsWith('/users/user-doc-42/custom_lists/list-a'),
    );
    expect(
      requests.last.path,
      endsWith('/users/user-doc-42/custom_lists/list-a/anime/frieren'),
    );

    // 5. Delete list marks deleting: true, deletes subcollection docs, then list doc.
    requests.clear();
    await service.deleteRemoteCustomList('list-a');
    expect(requests.map((r) => r.method), ['PATCH', 'GET', 'DELETE', 'DELETE']);
    expect(
      requests[0].path,
      endsWith('/users/user-doc-42/custom_lists/list-a'),
    );
    expect(
      requests[2].path,
      endsWith('/users/user-doc-42/custom_lists/list-a/anime/frieren'),
    );
    expect(
      requests[3].path,
      endsWith('/users/user-doc-42/custom_lists/list-a'),
    );
  });
}

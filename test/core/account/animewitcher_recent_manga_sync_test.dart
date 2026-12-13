import 'dart:convert';

import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/account/firestore_rest_client.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/storage/history_repository.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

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

final class _HistoryStorage extends MemoryStorageService {
  final Map<String, Map<String, dynamic>> history =
      <String, Map<String, dynamic>>{};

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

  @override
  Future<void> remove(String key) async {
    settings.remove(key);
  }

  @override
  List<Map<String, dynamic>> getWatchHistory() {
    final rows = history.values
        .map((row) => Map<String, dynamic>.from(row))
        .toList();
    rows.sort(
      (a, b) => ((b['timestamp'] as int?) ?? 0).compareTo(
        (a['timestamp'] as int?) ?? 0,
      ),
    );
    return rows;
  }

  @override
  Future<void> saveProgress(
    MultimediaItem item,
    int positionMillis,
    int durationMillis, {
    String? lastStreamUrl,
    String? lastEpisodeUrl,
    int? season,
    int? episode,
    String? episodeTitle,
    String? episodeServerName,
    String? episodeServerNumber,
    String? episodePosterUrl,
    int? timestamp,
    String? syncedAccountUid,
    int? syncedAt,
  }) async {
    history[item.url] = <String, dynamic>{
      'title': item.title,
      'url': item.url,
      'posterUrl': item.posterUrl,
      'contentType': item.contentType.name,
      'provider': item.provider,
      'year': item.year,
      'position': positionMillis,
      'duration': durationMillis,
      'lastEpisodeUrl': lastEpisodeUrl,
      'timestamp': timestamp ?? DateTime.now().millisecondsSinceEpoch,
      'animeWitcherSyncedUid': syncedAccountUid,
      'animeWitcherSyncedAt': syncedAt,
    };
  }

  @override
  Future<void> recordHistoryOpen(
    MultimediaItem item, {
    String? lastEpisodeUrl,
    int? season,
    int? episode,
    String? episodeTitle,
    String? episodeServerName,
    String? episodeServerNumber,
    String? episodePosterUrl,
  }) => saveProgress(
    item,
    0,
    0,
    lastEpisodeUrl: lastEpisodeUrl,
    episodeTitle: episodeTitle,
  );

  @override
  Future<void> markHistoryItemSynced(
    String mainUrl, {
    required String accountUid,
    int? syncedAt,
  }) async {
    final row = history[mainUrl];
    if (row == null) return;
    row['animeWitcherSyncedUid'] = accountUid;
    row['animeWitcherSyncedAt'] = syncedAt;
  }

  @override
  Future<void> removeFromHistory(String url) async {
    history.remove(url);
  }
}

Future<({AnimeWitcherAccountService service, _HistoryStorage storage})>
_signedInService(Dio dio) async {
  final storage = _HistoryStorage();
  final secure = _MemorySecureStorage();
  final session = AnimeWitcherSession(
    uid: 'uid-manga',
    idToken: 'valid-id-token',
    refreshToken: 'refresh-1',
    expiresAt: DateTime.now().add(const Duration(hours: 1)),
    signInMethod: AnimeWitcherSignInMethod.email,
    email: 'reader@example.invalid',
  );
  const profile = AnimeWitcherProfile(
    documentId: 'user-doc-99',
    uid: 'uid-manga',
    signInMethod: AnimeWitcherSignInMethod.email,
    email: 'reader@example.invalid',
    userName: 'Reader',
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
  return (service: service, storage: storage);
}

void main() {
  test('syncRecentManga, recordLastWatchedManga, and removeLastWatchedManga match Android v1.5.1 Firestore protocol', () async {
    final requests = <RequestOptions>[];
    final dio = Dio();
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          requests.add(options);
          if (options.method == 'GET' &&
              options.path.endsWith(
                '/documents/users/user-doc-99/last_watched_manga',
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
                          '/documents/users/user-doc-99/last_watched_manga/kingdom',
                      'fields': <String, dynamic>{
                        'date': <String, dynamic>{
                          'timestampValue': '2026-04-10T12:00:00Z',
                        },
                      },
                    },
                    <String, dynamic>{
                      'name':
                          'projects/animewitcher-1c66d/databases/(default)'
                          '/documents/users/user-doc-99/last_watched_manga/one-piece',
                      'fields': <String, dynamic>{
                        'date': <String, dynamic>{
                          'timestampValue': '2026-04-09T12:00:00Z',
                        },
                        'name': <String, dynamic>{'stringValue': 'One Piece'},
                        'poster_uri': <String, dynamic>{
                          'stringValue': 'https://cdn.invalid/op.jpg',
                        },
                        'type': <String, dynamic>{'stringValue': 'مانجا'},
                      },
                    },
                  ],
                },
              ),
            );
            return;
          }
          if (options.method == 'POST' &&
              options.path.endsWith('/documents:batchGet')) {
            handler.resolve(
              Response<dynamic>(
                requestOptions: options,
                statusCode: 200,
                data: jsonEncode(<Map<String, dynamic>>[
                  <String, dynamic>{
                    'found': <String, dynamic>{
                      'name':
                          'projects/animewitcher-1c66d/databases/(default)'
                          '/documents/manga_list/kingdom',
                      'fields': <String, dynamic>{
                        'name': <String, dynamic>{'stringValue': 'Kingdom'},
                        'poster_uri': <String, dynamic>{
                          'stringValue': 'https://cdn.invalid/kingdom.jpg',
                        },
                        'type': <String, dynamic>{'stringValue': 'مانجا'},
                      },
                    },
                  },
                ]),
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

    final fx = await _signedInService(dio);
    final repo = HistoryRepository(fx.storage, fx.service);

    // 1. Sync reads users/{docId}/last_watched_manga and batch-gets only un-migrated docs.
    await repo.syncRecentManga();
    final synced = repo.getWatchHistory();
    expect(synced.map((e) => e.item.title), ['Kingdom', 'One Piece']);
    expect(
      synced.every((e) => e.item.contentType == MultimediaContentType.manga),
      isTrue,
    );
    final batchCalls = requests
        .where((r) => r.path.endsWith('/documents:batchGet'))
        .toList();
    expect(batchCalls, hasLength(1));
    expect(
      ((batchCalls.single.data as Map)['documents'] as List),
      [contains('manga_list/kingdom')],
    );

    // 2. Opening a manga writes users/{docId}/last_watched_manga/{mangaId} with serverTimestamp date.
    requests.clear();
    final kingdom = synced.first.item;
    await repo.recordOpened(kingdom);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(requests.single.method, 'POST');
    expect(requests.single.path, endsWith('/documents:commit'));
    final write =
        ((requests.single.data as Map)['writes'] as List).single as Map;
    expect(
      (write['update'] as Map)['name'],
      endsWith('/users/user-doc-99/last_watched_manga/kingdom'),
    );
    expect(write['updateTransforms'], <Map<String, dynamic>>[
      <String, dynamic>{
        'fieldPath': 'date',
        'setToServerValue': 'REQUEST_TIME',
      },
    ]);

    // 3. Removing a manga deletes users/{docId}/last_watched_manga/{mangaId}.
    requests.clear();
    await repo.removeFromHistory(kingdom.url);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(requests.single.method, 'DELETE');
    expect(
      requests.single.path,
      endsWith('/users/user-doc-99/last_watched_manga/kingdom'),
    );
    expect(repo.getWatchHistory().map((e) => e.item.title), ['One Piece']);
  });
}

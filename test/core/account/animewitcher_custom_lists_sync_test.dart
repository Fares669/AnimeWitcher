import 'dart:convert';

import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/account/firestore_rest_client.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/features/library/domain/custom_library_list.dart';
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

void main() {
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

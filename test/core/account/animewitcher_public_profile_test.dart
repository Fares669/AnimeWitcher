import 'dart:async';
import 'dart:convert';

import 'package:animewitcher/core/account/animewitcher_account_config.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/account/animewitcher_comment_models.dart';
import 'package:animewitcher/core/account/firebase_auth_rest_client.dart';
import 'package:animewitcher/core/account/firestore_rest_client.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/memory_storage_service.dart';

const _root =
    'projects/${AnimeWitcherAccountConfig.projectId}/databases/(default)/documents/';
final _date = DateTime.utc(2026, 1, 2);

Map<String, dynamic> _doc(String path, Map<String, dynamic> fields) => {
  'name': '$_root$path',
  'fields': FirestoreValueCodec.encodeFields(fields),
};

class _Secure extends SecureTokenStorage {
  _Secure(super.storage);

  final values = <String, String>{};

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

class _Auth extends FirebaseAuthRestClient {
  @override
  Future<void> signOut() async {}
}

Matcher _accountError(String code) =>
    isA<AnimeWitcherAccountException>().having((e) => e.code, 'code', code);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AnimeWitcherAccountService service;
  late _Secure secure;
  late List<RequestOptions> requests;
  late FutureOr<Object?> Function(RequestOptions) respond;

  Future<void> restoreOwner() async {
    secure.values['animewitcher_account_session_v1'] = jsonEncode(
      AnimeWitcherSession(
        uid: 'auth-uid',
        idToken: 'fixture-token',
        refreshToken: 'fixture-refresh',
        expiresAt: DateTime.now().add(const Duration(hours: 1)),
        signInMethod: AnimeWitcherSignInMethod.email,
      ).toJson(),
    );
    secure.values['animewitcher_account_profile_v1'] = jsonEncode(
      const AnimeWitcherProfile(
        documentId: 'owner',
        uid: 'auth-uid',
        signInMethod: AnimeWitcherSignInMethod.email,
        email: 'owner@example.test',
        userName: 'owner@example.test',
        bio: 'بيانات صاحب الحساب',
      ).toJson(),
    );
    await service.restoreCachedSession();
  }

  setUp(() {
    final storage = MemoryStorageService();
    secure = _Secure(storage);
    requests = [];
    respond = (_) => fail('Unexpected Firestore operation');
    final dio = Dio()
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (request, handler) async {
            requests.add(request);
            final response = await respond(request);
            if (response == 403 || response == 404) {
              handler.reject(
                DioException(
                  requestOptions: request,
                  type: DioExceptionType.badResponse,
                  response: Response<dynamic>(
                    requestOptions: request,
                    statusCode: response as int,
                  ),
                ),
              );
              return;
            }
            handler.resolve(
              Response<dynamic>(
                requestOptions: request,
                statusCode: 200,
                data: response,
              ),
            );
          },
        ),
      );
    service = AnimeWitcherAccountService(
      storage: storage,
      secureStorage: secure,
      auth: _Auth(),
      firestore: FirestoreRestClient(dio: dio),
    );
  });

  test('public header is masked and only returns approved parsed fields', () async {
    respond = (_) => _doc('users/visitor', {
      'uid': 'private-auth-uid',
      'user_name': 'private@example.test',
      'email': 'private@example.test',
      'pic_uri': 'https://example.test/avatar.png',
      'cover_uri': 'file:///private.jpg',
      'bio': '  نبذة عامة  ',
      'country': 'الأردن',
      'birth_date': '٢٠٠٧',
      'registration_date': _date,
      'settings': {
        'show_fav_to_users': true,
        'show_comments_to_users': false,
        'show_reviews_to_users': 'true',
        'show_ads': true,
      },
      'statistics': {
        'total_time': 43200,
        'episodes_views': 4188,
        'movies_views': 0,
        'comments': 264,
        'reviews': 2,
        'not_seen_notif': 10,
      },
    });

    final profile = (await service.loadPublicProfile('visitor'))!;
    expect(profile.documentId, 'visitor');
    expect(profile.userName, isNull);
    expect(profile.photoUrl, 'https://example.test/avatar.png');
    expect(profile.coverUrl, isNull);
    expect(profile.bio, 'نبذة عامة');
    expect(profile.country, 'الأردن');
    expect(profile.birthYear, '2007');
    expect(profile.joinedAt?.toUtc(), _date);
    expect(profile.watchTime, const Duration(days: 30));
    expect(profile.watchedEpisodes, 4188);
    expect(profile.watchedMovies, 0);
    expect(profile.commentCount, isNull);
    expect(profile.reviewCount, 2);
    expect(profile.showFavorites, isTrue);
    expect(profile.showComments, isFalse);
    expect(profile.showReviews, isTrue);
    expect(requests.single.path, endsWith('/documents/users/visitor'));
    expect(requests.single.headers.containsKey('Authorization'), isFalse);
    expect(
      requests.single.uri.queryParametersAll['mask.fieldPaths'],
      unorderedEquals([
        'user_name',
        'pic_uri',
        'cover_uri',
        'bio',
        'country',
        'birth_date',
        'registration_date',
        'statistics.episodes_views',
        'statistics.movies_views',
        'statistics.total_time',
        'statistics.comments',
        'statistics.reviews',
        'settings.show_fav_to_users',
        'settings.show_comments_to_users',
        'settings.show_reviews_to_users',
      ]),
    );
  });

  test('invalid profile keys are rejected and foreign identities ignored', () async {
    for (final id in [
      '',
      '..',
      '../own',
      'users/other',
      '%2fother',
      'user@example.test',
      'https://example.test/other',
    ]) {
      await expectLater(
        service.loadPublicProfile(id),
        throwsA(_accountError('invalid-profile-id')),
      );
    }
    expect(requests, isEmpty);
    respond = (_) => {
      ..._doc('users/visitor', {'user_name': 'Should not leak'}),
      'name': 'projects/unrelated/databases/(default)/documents/users/visitor',
    };
    expect(await service.loadPublicProfile('visitor'), isNull);
  });

  test('hidden or malformed flags prevent all three visitor section queries', () async {
    respond = (_) => _doc('users/visitor', {
      'settings': {
        'show_fav_to_users': false,
        'show_reviews_to_users': -1,
      },
    });
    await expectLater(
      service.loadPublicProfileFavorites('visitor'),
      throwsA(_accountError('profile-section-private')),
    );
    for (final kind in AnimeWitcherSocialKind.values) {
      await expectLater(
        service.loadPublicProfileActivity('visitor', kind: kind),
        throwsA(_accountError('profile-section-private')),
      );
    }
    expect(requests, hasLength(3));
    expect(requests.every((request) => request.method == 'GET'), isTrue);
  });

  test('favorites resolve exact native catalog references in one batch', () async {
    respond = (request) {
      if (request.method == 'GET') {
        return _doc('users/visitor', {
          'settings': {'show_fav_to_users': true},
        });
      }
      if (request.path.endsWith(':runQuery')) {
        return [
          for (final (row, path) in [
            ('favorite-a', 'anime_list/anime-a'),
            ('favorite-duplicate', 'anime_list/anime-a'),
            ('other-source', 'users/owner'),
            ('favorite-b', 'anime_list/anime-b'),
          ])
            {
              'document': _doc('users/visitor/fav_anime/$row', {
                'anime_doc_id': path,
                'date': _date,
                'image': 'https://example.test/untrusted.png',
              }),
            },
        ];
      }
      return [
        {
          'found': _doc('anime_list/anime-a', {
            'name': 'Anime A',
            'poster_uri': 'https://example.test/poster.webp',
          }),
        },
        {'missing': '${_root}anime_list/anime-b'},
      ];
    };

    final page = await service.loadPublicProfileFavorites('visitor');
    expect(page.hasMore, isFalse);
    expect(page.items.single.title, 'Anime A');
    expect(page.items.single.url, 'https://animewitcher.com/watch/anime-a');
    expect(page.items.single.posterUrl, 'https://example.test/poster.webp');
    expect(requests[1].path, endsWith('/documents/users/visitor:runQuery'));
    final query = requests[1].data['structuredQuery'] as Map;
    expect(query['select']['fields'], [
      {'fieldPath': 'anime_doc_id'},
      {'fieldPath': 'date'},
    ]);
    expect(requests.last.data['documents'], [
      '${_root}anime_list/anime-a',
      '${_root}anime_list/anime-b',
    ]);
    expect(page.cursor?.fields.keys, ['date']);
  });

  test('activity masks candidate text and excludes hidden or foreign rows', () async {
    const published = 'anime_list/anime-a/comments/public';
    const changed = 'anime_list/anime-b/comments/changed';
    respond = (request) {
      if (request.method == 'GET') {
        return _doc('users/visitor', {
          'settings': {'show_comments_to_users': true},
          'user_name': 'Public author',
        });
      }
      if (request.path.endsWith(':runQuery')) {
        return [
          for (final (path, user, visible) in [
            (published, 'visitor', true),
            ('anime_list/anime-a/comments/pending', 'visitor', false),
            ('anime_list/anime-a/comments/foreign', 'another', true),
            ('anime_list/anime-a/reviews/wrong-kind', 'visitor', true),
            ('malformed', 'visitor', true),
            (changed, 'visitor', true),
          ])
            {
              'document': _doc(path, {
                'user_id': user,
                'published': visible,
                'date': _date,
              }),
            },
        ];
      }
      return [
        {
          'found': _doc(published, {
            'user_id': 'visitor',
            'published': true,
            'comment': 'نص منشور',
            'user': {'name': 'old@example.test'},
          }),
        },
        {
          'found': _doc(changed, {
            'user_id': 'visitor',
            'published': false,
            'comment': 'تم إخفاؤه بعد الطلب الأول',
          }),
        },
      ];
    };

    final page = await service.loadPublicProfileActivity(
      'visitor',
      kind: AnimeWitcherSocialKind.comments,
    );
    expect(page.items.single.text, 'نص منشور');
    expect(page.items.single.userName, 'Public author');
    final query = requests[1].data['structuredQuery'] as Map;
    expect(query['select']['fields'], [
      {'fieldPath': 'published'},
      {'fieldPath': 'user_id'},
      {'fieldPath': 'date'},
    ]);
    expect(query['where']['fieldFilter']['value'], {'stringValue': 'visitor'});
    expect(requests.last.data['documents'], ['$_root$published', '$_root$changed']);
  });

  test('next activity page rechecks visibility and rejects cross-section cursor', () async {
    var visible = true;
    respond = (request) => request.method == 'GET'
        ? _doc('users/visitor', {
            'settings': {'show_reviews_to_users': visible},
          })
        : [
            for (var index = 0; index < 10; index++)
              {
                'document': _doc('anime_list/show/reviews/r$index', {
                  'published': false,
                  'user_id': 'visitor',
                  'date': _date,
                }),
              },
          ];
    final first = await service.loadPublicProfileActivity(
      'visitor',
      kind: AnimeWitcherSocialKind.reviews,
    );
    expect(first.items, isEmpty);
    expect(first.hasMore, isTrue);
    await expectLater(
      service.loadPublicProfileActivity(
        'another',
        kind: AnimeWitcherSocialKind.reviews,
        cursor: first.cursor,
      ),
      throwsArgumentError,
    );
    visible = false;
    await expectLater(
      service.loadPublicProfileActivity(
        'visitor',
        kind: AnimeWitcherSocialKind.reviews,
        cursor: first.cursor,
      ),
      throwsA(_accountError('profile-section-private')),
    );
    expect(requests.map((r) => r.method), ['GET', 'POST', 'GET']);
  });

  test('visitor sort choices preserve private projections and cursor order', () async {
    respond = (request) {
      if (request.method == 'GET') {
        return _doc('users/visitor', {
          'settings': {'show_reviews_to_users': true},
        });
      }
      final query = request.data['structuredQuery'] as Map;
      if (query.containsKey('startAt')) return <dynamic>[];
      return [
        for (var index = 0; index < 10; index++)
          {
            'document': _doc('anime_list/show/reviews/r$index', {
              'published': false,
              'user_id': 'visitor',
              'date': _date,
              'likes': 100 - index,
            }),
          },
      ];
    };
    for (final sort in AnimeWitcherCommentSort.values) {
      final page = await service.loadPublicProfileActivity(
        'visitor',
        kind: AnimeWitcherSocialKind.reviews,
        sort: sort,
      );
      final query = requests.last.data['structuredQuery'] as Map;
      final direction = sort.descending ? 'DESCENDING' : 'ASCENDING';
      expect(query['select']['fields'], [
        {'fieldPath': 'published'},
        {'fieldPath': 'user_id'},
        {'fieldPath': sort.orderField},
      ]);
      expect(query['orderBy'], [
        {
          'field': {'fieldPath': sort.orderField},
          'direction': direction,
        },
        {
          'field': {'fieldPath': '__name__'},
          'direction': direction,
        },
      ]);
      expect(page.items, isEmpty);
      expect(page.hasMore, isTrue);

      final otherSort = sort == AnimeWitcherCommentSort.oldest
          ? AnimeWitcherCommentSort.newest
          : AnimeWitcherCommentSort.oldest;
      final count = requests.length;
      await expectLater(
        service.loadPublicProfileActivity(
          'visitor',
          kind: AnimeWitcherSocialKind.reviews,
          sort: otherSort,
          cursor: page.cursor,
        ),
        throwsArgumentError,
      );
      expect(requests.length, count);

      final next = await service.loadPublicProfileActivity(
        'visitor',
        kind: AnimeWitcherSocialKind.reviews,
        sort: sort,
        cursor: page.cursor,
      );
      final nextQuery = requests.last.data['structuredQuery'] as Map;
      expect(nextQuery['startAt'], {
        'values': [
          FirestoreValueCodec.encode(sort.orderField == 'likes' ? 91 : _date),
          {'referenceValue': '${_root}anime_list/show/reviews/r9'},
        ],
        'before': false,
      });
      expect(next.hasMore, isFalse);
    }
    expect(requests.where((r) => r.path.endsWith(':batchGet')), isEmpty);
  });

  test('owner can see all sections but stale requests cannot cross sign-out', () async {
    await restoreOwner();
    expect(service.ownsProfileDocument('owner'), isTrue);
    expect(service.ownsProfileDocument('auth-uid'), isFalse);
    respond = (_) => _doc('users/owner', {
      'settings': {'show_fav_to_users': false, 'show_comments_to_users': false},
      'statistics': {'comments': 4},
    });
    final profile = (await service.loadPublicProfile('owner'))!;
    expect(profile.showFavorites, isTrue);
    expect(profile.showComments, isTrue);
    expect(profile.showReviews, isTrue);
    expect(profile.commentCount, 4);
    expect(requests.single.headers['Authorization'], 'Bearer fixture-token');

    final entered = Completer<void>();
    final response = Completer<Object?>();
    respond = (_) {
      entered.complete();
      return response.future;
    };
    final loading = service.loadPublicProfileFavorites('owner');
    final verified = expectLater(
      loading,
      throwsA(_accountError('session-changed')),
    );
    await entered.future;
    await service.signOut();
    response.complete(_doc('users/owner', const {}));
    await verified;
    expect(requests, hasLength(2));
  });

  test('denied visitor profile never falls back to a broader read', () async {
    respond = (_) => 403;
    await expectLater(
      service.loadPublicProfile('visitor'),
      throwsA(_accountError('permission-denied')),
    );
    expect(requests, hasLength(1));

    await restoreOwner();
    final ownFallback = (await service.loadPublicProfile('owner'))!;
    expect(ownFallback.userName, isNull);
    expect(ownFallback.bio, 'بيانات صاحب الحساب');
    expect(ownFallback.watchedEpisodes, isNull);
    expect(requests, hasLength(2));
  });
}

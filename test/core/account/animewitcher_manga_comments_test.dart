import 'dart:convert';

import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/account/animewitcher_comment_models.dart';
import 'package:animewitcher/core/account/animewitcher_notification_models.dart';
import 'package:animewitcher/core/account/firestore_rest_client.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/memory_storage_service.dart';

MultimediaItem _manga({
  String url = 'https://animewitcher.com/manga/work-1',
  String? id,
  String? provider = animeWitcherNativeProviderId,
  MultimediaContentType type = MultimediaContentType.manga,
}) => MultimediaItem(
  title: 'مانجا الاختبار',
  url: url,
  posterUrl: '',
  contentType: type,
  provider: provider,
  syncData: id == null ? null : {'mangaId': id},
);

class _SessionStore extends SecureTokenStorage {
  _SessionStore(super.storage);

  @override
  Future<String?> read(String key) async => switch (key) {
    'animewitcher_account_session_v1' => jsonEncode(
      AnimeWitcherSession(
        uid: 'uid',
        idToken: 'test-token',
        refreshToken: 'test-refresh',
        expiresAt: DateTime.now().add(const Duration(hours: 2)),
        signInMethod: AnimeWitcherSignInMethod.email,
      ).toJson(),
    ),
    'animewitcher_account_profile_v1' => jsonEncode(
      const AnimeWitcherProfile(
        documentId: 'viewer',
        uid: 'uid',
        signInMethod: AnimeWitcherSignInMethod.email,
      ).toJson(),
    ),
    _ => null,
  };
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('native manga and legacy catalog URLs resolve one literal work ID', () {
    final target = animeWitcherMangaCommentTarget(
      _manga(
        url: 'https://animewitcher.com/manga/Title%20%2520',
        id: 'Title %20',
        provider: 'Local',
      ),
    )!;
    expect(target.collectionPath, 'manga_list/Title %20/comments');
    expect(target.sourceDocumentPath, 'manga_list/Title %20');
    expect(target.publishFields, {
      'manga_id': 'Title %20',
      'manga_name': 'مانجا الاختبار',
    });
    expect(target.isReviews, false);
    expect(
      animeWitcherMangaCommentTarget(_manga(provider: null))?.mangaId,
      'work-1',
    );
  });

  test('foreign items, mismatched IDs and nested paths have no action', () {
    for (final item in [
      _manga(provider: 'some.other.provider'),
      _manga(url: 'https://foreign.test/manga/work-1', provider: null),
      _manga(type: MultimediaContentType.anime),
      _manga(id: 'different'),
      _manga(url: 'https://animewitcher.com/watch/work-1'),
      _manga(url: 'https://animewitcher.com/manga/work-1/chapters/ch-1'),
      _manga(url: 'https://animewitcher.com/manga/work%2Fnested'),
      _manga(url: 'https://animewitcher.com/manga/%00'),
      _manga(url: 'https://animewitcher.com/manga/%FF'),
    ]) {
      expect(animeWitcherMangaCommentTarget(item), isNull, reason: item.url);
    }
  });

  test('a manga or comment ID named reviews is not a review collection', () {
    expect(animeWitcherIsReviewPath('manga_list/reviews/comments/c'), isFalse);
    expect(animeWitcherIsReviewPath('manga_list/m/comments/reviews'), isFalse);
    expect(
      animeWitcherIsReviewPath('anime_list/a/reviews/r/replies/p'),
      isTrue,
    );
  });

  test(
    'tag fields are preserved on edit/like but malformed IDs are ignored',
    () {
      AnimeWitcherComment decode(Object? id, Object? name) =>
          AnimeWitcherComment.fromDocument(
            FirestoreDocument(
              id: 'c',
              path: 'manga_list/work-1/comments/c',
              fields: {'comment': 'مرحبا', 'manga_id': id, 'manga_name': name},
            ),
          );
      final updated = decode(
        'work-1',
        'اسم',
      ).copyWith(likedByMe: true, likes: 4);
      expect(updated.mangaId, 'work-1');
      expect(updated.mangaName, 'اسم');
      expect(
        updated.repliesCollectionPath,
        'manga_list/work-1/comments/c/replies',
      );
      for (final id in [null, '..', 'x/y', 123, 'x\\y']) {
        expect(decode(id, 'اسم').mangaId, isNull);
      }
      expect(decode('work-1', {'ar': 'اسم'}).mangaName, isNull);
    },
  );

  test('four APK manga interaction types link only to the parent comment', () {
    const path = 'manga_list/work-1/comments/c';
    const fields = {
      'manga_name': 'اسم المانجا',
      'anime_name': 'another work',
      'comment_doc_ref': path,
      'user': {'name': 'سارة'},
    };
    for (final action in {
      'like': 'أعجب بتعليقك',
      'reply': 'رد على تعليقك',
      'reply_like': 'أعجب بردك',
      'reply_tag': 'أشار إليك في رد',
    }.entries) {
      final notification = AnimeWitcherNotification.fromDocument(
        FirestoreDocument(
          id: 'n',
          path: 'users/viewer/notifications/n',
          fields: {...fields, 'type': 'manga_comment_${action.key}'},
        ),
      );
      expect(notification.targetPath, path);
      expect(notification.message, 'سارة ${action.value} • اسم المانجا');
    }
    for (final invalid in [
      'manga_list/work-1',
      '$path/replies/r',
      'manga_list/work-1/chapters/ch',
      'manga_list/work-1/comments/..',
    ]) {
      expect(animeWitcherNotificationTargetPath(invalid), isNull);
    }
  });

  test('server contracts for posting, tagged replies, likes and opening a notification', () async {
    const parent = 'manga_list/work-1/comments/c';
    const prefix = 'projects/animewitcher-1c66d/databases/(default)/documents/';
    final commentFields = {
      'comment': 'رائع',
      'user_id': 'author',
      'published': true,
      'manga_id': 'work-1',
      'manga_name': 'مانجا الاختبار',
    };
    final docs = <String, Map<String, dynamic>>{
      'users/viewer': {'banned': false},
      'manga_list/work-1': {'comments_closed': false},
      parent: commentFields,
    };
    final requests = <RequestOptions>[];
    Map<String, Object?>? maskedResponseOverride;
    final dio = Dio()
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (o, h) {
            requests.add(o);
            final path = o.path.split('/documents/').last;
            dynamic body;
            if (o.path.endsWith(':runQuery')) {
              body = <Object?>[];
            } else if (o.path.endsWith(':commit')) {
              body = <String, Object?>{};
            } else if (o.method == 'PATCH') {
              body = {'name': '$prefix$path', 'fields': o.data['fields']};
            } else if (o.method == 'GET' &&
                path == parent &&
                o.queryParameters.containsKey('mask.fieldPaths') &&
                maskedResponseOverride != null) {
              body = maskedResponseOverride;
            } else if (o.method == 'GET' && docs.containsKey(path)) {
              body = {
                'name': '$prefix$path',
                'fields': FirestoreValueCodec.encodeFields(docs[path]!),
              };
            } else {
              body = <String, Object?>{};
            }
            h.resolve(
              Response<dynamic>(requestOptions: o, statusCode: 200, data: body),
            );
          },
        ),
      );
    final storage = MemoryStorageService();
    final service = AnimeWitcherAccountService(
      storage: storage,
      secureStorage: _SessionStore(storage),
      firestore: FirestoreRestClient(dio: dio),
    );
    await service.restoreCachedSession();
    final target = animeWitcherMangaCommentTarget(_manga())!;
    await service.loadComments(target);
    expect(
      requests.single.path,
      endsWith('/documents/manga_list/work-1:runQuery'),
    );
    final query = requests.single.data['structuredQuery'];
    expect(query['from'], [
      {'collectionId': 'comments'},
    ]);
    expect(query['where']['fieldFilter']['field']['fieldPath'], 'published');
    expect(query['where']['fieldFilter']['value'], {'booleanValue': true});
    expect(query['orderBy'][0]['field']['fieldPath'], 'date');
    expect(query['orderBy'][0]['direction'], 'DESCENDING');

    await service.publishComment(target, '  أهلا  ', spoiler: true);
    final post = requests.last;
    expect(post.method, 'PATCH');
    expect(
      post.path,
      matches(RegExp(r'/documents/manga_list/work-1/comments/[^/]+$')),
    );
    expect(post.headers['Authorization'], 'Bearer test-token');
    expect(
      post.data['fields'],
      FirestoreValueCodec.encodeFields({
        'comment': 'أهلا',
        'likes': 0,
        'replies': 0,
        'user_id': 'viewer',
        'spoiler': true,
        'manga_id': 'work-1',
        'manga_name': 'مانجا الاختبار',
      }),
    );

    final notification = AnimeWitcherNotification.fromDocument(
      const FirestoreDocument(
        id: 'n',
        path: 'users/viewer/notifications/n',
        fields: {'type': 'manga_comment_reply_tag', 'comment_doc_ref': parent},
      ),
    );
    final comment = (await service.loadNotificationTarget(notification))!;
    expect(comment.mangaId, 'work-1');
    expect(comment.text, 'رائع');
    expect(requests.last.path, endsWith('/documents/$parent'));
    await service.publishReply(
      comment,
      '@ليان شكراً',
      userTagId: 'tagged-user',
    );
    final reply = requests.last;
    expect(reply.path, matches(RegExp('/documents/$parent/replies/[^/]+\$')));
    expect(
      reply.data['fields'],
      FirestoreValueCodec.encodeFields({
        'comment': '@ليان شكراً',
        'likes': 0,
        'user_id': 'viewer',
        'user_tag': 'tagged-user',
      }),
    );
    // A reply ACK has no numeric total. This uses the same canonical parent
    // GET as notifications, masked to the two known count fields and status.
    docs[parent] = {...commentFields, 'replies': 3, 'comments': 99};
    final countStart = requests.length;
    expect(await service.loadCommentReplyCount(comment), 3);
    final countRead = requests.last;
    expect(requests.length, countStart + 1);
    expect(countRead.method, 'GET');
    expect(countRead.path, endsWith('/documents/$parent'));
    expect(countRead.headers['Authorization'], 'Bearer test-token');
    expect(countRead.queryParameters['mask.fieldPaths'], [
      'replies',
      'comments',
      'published',
    ]);

    for (final (fields, expected) in <(Map<String, dynamic>, int?)>[
      ({'comments': '4', 'published': true}, 4),
      ({'replies': 0, 'published': true}, 0),
      ({'replies': -1, 'published': true}, null),
      ({'replies': 1.5, 'published': true}, null),
      ({'replies': 'not a count', 'comments': 6}, null),
      ({'published': true}, null),
      ({'replies': 9, 'published': false}, null),
    ]) {
      docs[parent] = fields;
      expect(await service.loadCommentReplyCount(comment), expected);
    }
    maskedResponseOverride = {
      'name': '$prefix$parent',
      'fields': {
        'replies': {'integerValue': 'not-an-integer'},
      },
    };
    expect(await service.loadCommentReplyCount(comment), isNull);
    maskedResponseOverride = {
      'name': '$prefix$parent-sibling',
      'fields': FirestoreValueCodec.encodeFields({'replies': 8}),
    };
    expect(await service.loadCommentReplyCount(comment), isNull);
    maskedResponseOverride = null;
    final safeRequestCount = requests.length;
    final nonParent = AnimeWitcherComment.fromDocument(
      const FirestoreDocument(id: 'r', path: '$parent/replies/r', fields: {}),
    );
    expect(await service.loadCommentReplyCount(nonParent), isNull);
    expect(requests.length, safeRequestCount);
    docs[parent] = commentFields;

    final liked = await service.toggleCommentLike(comment);
    expect(liked.likedByMe, true);
    expect(liked.mangaName, 'مانجا الاختبار');
    expect(
      requests.last.data['writes'][0]['update']['name'],
      '$prefix$parent/likes/viewer',
    );
    expect(requests.last.data['writes'][0]['updateTransforms'], [
      {'fieldPath': 'date', 'setToServerValue': 'REQUEST_TIME'},
    ]);
    await service.toggleCommentLike(liked);
    expect(requests.last.method, 'DELETE');
    expect(requests.last.path, endsWith('/documents/$parent/likes/viewer'));
    expect(requests.any((r) => r.path.contains('/chapters/')), false);
  });
}

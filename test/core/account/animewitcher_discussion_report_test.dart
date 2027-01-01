import 'dart:convert';

import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/account/animewitcher_discussion_report.dart';
import 'package:animewitcher/core/account/animewitcher_comment_models.dart';
import 'package:animewitcher/core/account/firestore_rest_client.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/memory_storage_service.dart';

class _Tokens extends SecureTokenStorage {
  _Tokens(super.storage);

  final values = <String, String>{};

  @override
  Future<String?> read(String key) async => values[key];
}

AnimeWitcherComment _entry(
  String path, {
  String userId = 'author',
  String? id,
  bool published = true,
}) => AnimeWitcherComment(
  id: id ?? path.split('/').last,
  path: path,
  text: 'Example discussion',
  userId: userId,
  userName: 'Author',
  likes: 0,
  replies: 0,
  spoiler: false,
  published: published,
);

Matcher _error(String code) =>
    isA<AnimeWitcherAccountException>().having((e) => e.code, 'code', code);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AnimeWitcherAccountService account;
  late _Tokens tokens;
  late List<RequestOptions> requests;
  late bool denied;

  Future<void> restoreAccount(String uid, {String? docId}) async {
    tokens.values['animewitcher_account_session_v1'] = jsonEncode(
      AnimeWitcherSession(
        uid: uid,
        idToken: 'test-token-$uid',
        refreshToken: 'unused-test-refresh',
        expiresAt: DateTime.now().add(const Duration(hours: 1)),
        signInMethod: AnimeWitcherSignInMethod.email,
      ).toJson(),
    );
    tokens.values['animewitcher_account_profile_v1'] = jsonEncode(
      AnimeWitcherProfile(
        documentId: docId ?? 'profile-$uid',
        uid: uid,
        signInMethod: AnimeWitcherSignInMethod.email,
      ).toJson(),
    );
    await account.restoreCachedSession();
  }

  setUp(() {
    final storage = MemoryStorageService();
    tokens = _Tokens(storage);
    requests = [];
    denied = false;
    final dio = Dio()
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (req, handler) {
            requests.add(req);
            final path = req.uri.pathSegments.join('/');
            if (denied) {
              handler.reject(
                DioException(
                  requestOptions: req,
                  type: DioExceptionType.badResponse,
                  response: Response<dynamic>(
                    requestOptions: req,
                    statusCode: 403,
                    data: const {
                      'error': {'status': 'PERMISSION_DENIED'},
                    },
                  ),
                ),
              );
              return;
            }
            final body = req.data as Map<String, dynamic>;
            handler.resolve(
              Response<dynamic>(
                requestOptions: req,
                statusCode: 200,
                data: {'name': path, 'fields': body['fields']},
              ),
            );
          },
        ),
      );
    account = AnimeWitcherAccountService(
      storage: storage,
      secureStorage: tokens,
      firestore: FirestoreRestClient(dio: dio),
    );
  });

  test('only canonical native posts and direct replies can be reported', () {
    for (final path in [
      'anime_list/anime/comments/c',
      'anime_list/anime/reviews/r',
      'anime_list/anime/reviews/r/replies/p',
      'anime_list/anime/episodes/e/comments/c/replies/p',
      'manga_list/عمل 1/comments/c',
      'news/n/comments/c',
      'characters_list/ch/comments/c',
    ]) {
      expect(animeWitcherCanReportDiscussion(_entry(path)), isTrue, reason: path);
    }
    for (final path in [
      'users/a/comments/c',
      'anime_list/anime/reviews/r/replies/p/replies/nested',
      'anime_list/anime/episodes/e/reviews/r',
      'anime_list/anime/comments/c/reports/u',
      'anime_list/anime//comments/c',
      'anime_list/../comments/c',
      '/anime_list/anime/comments/c',
      'anime_list/anime/comments/..',
      'anime_list/anime/comments/a\\b',
      'anime_list/anime/comments/\x01',
    ]) {
      expect(
        animeWitcherCanReportDiscussion(_entry(path)),
        isFalse,
        reason: path,
      );
    }
    expect(
      animeWitcherCanReportDiscussion(
        _entry('anime_list/anime/reviews/r', published: false),
      ),
      isFalse,
    );
    expect(
      animeWitcherCanReportDiscussion(
        _entry('anime_list/anime/comments/c', id: 'other'),
      ),
      isFalse,
    );
  });

  for (final (path, reason, wireValue) in [
    (
      'manga_list/عمل 1/comments/c',
      AnimeWitcherDiscussionReportReason.spoiler,
      'spoiler',
    ),
    (
      'anime_list/anime/reviews/r',
      AnimeWitcherDiscussionReportReason.offense,
      'offense',
    ),
    (
      'anime_list/anime/reviews/r/replies/p',
      AnimeWitcherDiscussionReportReason.spam,
      'spam',
    ),
  ]) {
    test('writes the exact native report contract for $wireValue', () async {
      await restoreAccount('viewer');
      final entry = _entry(path);
      final submit = account.beginDiscussionReport(entry);
      expect(requests, isEmpty, reason: 'Opening does not submit the report.');
      await submit(reason);
      final request = requests.single;
      expect(request.method, 'PATCH');
      expect(
        request.uri.pathSegments.join('/'),
        endsWith('/documents/$path/reports/profile-viewer'),
      );
      expect(request.queryParameters, isEmpty);
      expect(request.headers['Authorization'], 'Bearer test-token-viewer');
      expect(request.data, {
        'fields': {
          'report': {'stringValue': wireValue},
        },
      });
      // Closing/reopening the choice or retrying a lost response cannot
      // create a second report for the same reporter and target.
      await account.beginDiscussionReport(entry)(reason);
      expect(requests.last.uri, request.uri);
    });
  }

  test('cannot write as a guest, for yourself, or under a stale account', () async {
    final entry = _entry('anime_list/anime/comments/c');
    expect(
      () => account.beginDiscussionReport(entry),
      throwsA(_error('not-signed-in')),
    );
    await restoreAccount('viewer');
    expect(
      () => account.beginDiscussionReport(
        _entry(entry.path, userId: 'profile-viewer'),
      ),
      throwsA(_error('invalid-report-target')),
    );
    expect(
      () => account.beginDiscussionReport(_entry('users/a/comments/c')),
      throwsA(_error('invalid-report-target')),
    );
    final submit = account.beginDiscussionReport(entry);
    await restoreAccount('other-viewer');
    await expectLater(
      submit(AnimeWitcherDiscussionReportReason.offense),
      throwsA(_error('session-changed')),
    );
    expect(requests, isEmpty);
  });

  test('returns a permission failure, never a fake success', () async {
    await restoreAccount('viewer');
    denied = true;
    final submit = account.beginDiscussionReport(
      _entry('anime_list/anime/reviews/r'),
    );
    await expectLater(
      submit(AnimeWitcherDiscussionReportReason.spam),
      throwsA(_error('permission-denied')),
    );
    expect(requests, hasLength(1));
  });
}

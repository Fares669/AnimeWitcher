import 'dart:convert';

import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/account/animewitcher_title_report.dart';
import 'package:animewitcher/core/account/firestore_rest_client.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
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

AnimeWitcherTitleReportTarget? target(
  String url, {
  bool manga = false,
  String? provider,
}) => AnimeWitcherTitleReportTarget.fromItem(
  MultimediaItem(
    title: 'Work',
    url: url,
    posterUrl: '',
    provider: provider,
    contentType: manga
        ? MultimediaContentType.manga
        : MultimediaContentType.anime,
  ),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final anime = target('https://www.animewitcher.com/watch/عمل%201/')!;
  final manga = target('https://animewitcher.com/manga/title', manga: true)!;
  late AnimeWitcherAccountService account;
  late _Tokens tokens;
  late List<RequestOptions> requests;

  Future<void> restoreAccount(String uid) async {
    tokens.values['animewitcher_account_session_v1'] = jsonEncode(
      AnimeWitcherSession(
        uid: uid,
        idToken: 'token-$uid',
        refreshToken: 'unused',
        expiresAt: DateTime.now().add(const Duration(hours: 1)),
        signInMethod: AnimeWitcherSignInMethod.email,
      ).toJson(),
    );
    tokens.values['animewitcher_account_profile_v1'] = jsonEncode(
      AnimeWitcherProfile(
        documentId: 'doc-$uid',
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
    final dio = Dio()
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (req, handler) {
            requests.add(req);
            handler.resolve(
              Response(
                requestOptions: req,
                statusCode: 200,
                data: <String, dynamic>{},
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

  test(
    'only native catalog URLs and individual Firestore documents are targets',
    () {
      expect(anime.collection, 'anime_list/عمل 1/reports');
      expect(manga.collection, 'manga_list/title/reports');
      expect(
        target('https://animewitcher.com/watch/ok', provider: 'WitAnime'),
        isNull,
      );
      expect(target('https://example.com/manga/id', manga: true), isNull);
      expect(target('https://animewitcher.com/manga/id'), isNull);
      expect(target('https://animewitcher.com/watch/id', manga: true), isNull);
      expect(target('https://animewitcher.com/watch/a%2Fb'), isNull);
      expect(target('https://animewitcher.com/watch/%FF'), isNull);
      expect(target('https://animewitcher.com/watch/'), isNull);
      expect(target('https://animewitcher.com/watch/abc/episodes/1'), isNull);
    },
  );

  for (final (work, field, collection, id) in [
    (anime, 'anime_id', 'anime_list', 'عمل 1'),
    (manga, 'manga_id', 'manga_list', 'title'),
  ]) {
    test(
      'a $collection report is a single authenticated write matching the APK schema',
      () async {
        await restoreAccount('a');
        final submit = account.beginTitleReport(work);
        expect(requests, isEmpty);
        await submit('  الصورة خاطئة  ');
        final request = requests.single;
        expect(request.method, 'POST');
        expect(request.path, endsWith('/documents:commit'));
        expect(request.headers['Authorization'], 'Bearer token-a');
        final write = request.data['writes'].single as Map;
        final update = write['update'] as Map;
        final name = update['name'] as String;
        final reportId = name.split('/').last;
        expect(reportId, matches(RegExp(r'^[A-Za-z0-9]{20}$')));
        expect(name, endsWith('/documents/$collection/$id/reports/$reportId'));
        expect(update['fields'], {
          'id': {'stringValue': reportId},
          field: {'stringValue': id},
          'problem': {'stringValue': 'الصورة خاطئة'},
        });
        expect(write['updateTransforms'], [
          {'fieldPath': 'date', 'setToServerValue': 'REQUEST_TIME'},
        ]);
        expect(write.containsKey('updateMask'), isFalse);

        // A retry within the same dialog cannot create a second report.
        await submit('الصورة خاطئة');
        expect(requests[1].data['writes'].single['update']['name'], name);
        await account.beginTitleReport(work)('another issue');
        expect(
          requests[2].data['writes'].single['update']['name'],
          isNot(name),
        );
      },
    );
  }

  test('rejects signed-out, empty, oversized, or stale-account reports before writing', () async {
    expect(
      () => account.beginTitleReport(anime),
      throwsA(isA<AnimeWitcherAccountException>()),
    );
    await restoreAccount('a');
    final submit = account.beginTitleReport(anime);
    for (final raw in ['  \n  ', 'x' * (animeWitcherReportProblemLimit + 1)]) {
      await expectLater(
        submit(raw),
        throwsA(isA<AnimeWitcherAccountException>()),
      );
    }
    await restoreAccount('b');
    await expectLater(
      submit('valid text'),
      throwsA(
        isA<AnimeWitcherAccountException>().having(
          (e) => e.code,
          'code',
          'session-changed',
        ),
      ),
    );
    expect(requests, isEmpty);
  });
}

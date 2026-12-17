import 'dart:convert';

import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/account/animewitcher_episode_rating.dart';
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  EpisodeRatingTarget? target(String url, {String? provider, String? parent}) =>
      EpisodeRatingTarget.from(
        MultimediaItem(
          title: 'Work',
          url: parent ?? 'https://animewitcher.com/watch/series',
          posterUrl: '',
          provider: provider ?? 'AnimeWitcher',
          contentType: MultimediaContentType.anime,
        ),
        Episode(episode: 12, name: 'Final', url: url),
      );

  test(
    'only matching canonical native episode documents can receive votes',
    () {
      final episode = target('series|ep%2012')!;
      expect(episode.path, 'anime_list/series/episodes/ep 12');
      expect(episode, target('series|ep%2012'));
      expect(episode, isNot(target('series|special')));
      expect(target('series|ep', provider: 'WitAnime'), isNull);
      expect(
        target('series|ep', parent: 'https://other.test/watch/series'),
        isNull,
      );
      for (final url in [
        'other|ep',
        'series|',
        'series|.',
        'series|%2F',
        'series|%FF',
        'series|ep/rates/u',
        '12',
      ]) {
        expect(target(url), isNull, reason: url);
      }
      expect(() => episode.votePath('../admin'), throwsFormatException);
      expect(target('series|ep%2520')!.path, endsWith('/ep%20'));
    },
  );

  test('shares are truncated, replacement subtracts once and tapping again removes', () {
    final initial = EpisodeRating.fromServer({'star2': 1, 'star3': 1}, null);
    final first = initial.choose(4);
    expect(initial.selected, isNull);
    expect(first.selected, 4);
    expect(first.percent(4), 33);
    final changed = first.choose(5);
    expect(changed.percent(4), 0);
    expect(changed.percent(5), 33);
    final withdrawn = changed.choose(5);
    expect(withdrawn.selected, isNull);
    expect(withdrawn.percent(3), 50);
    expect(EpisodeRating.fromServer(null, 2).choose(5).percent(5), 100);
    expect(() => first.choose(6), throwsRangeError);
    expect(
      () => EpisodeRating.fromServer({'star1': -1}, null),
      throwsFormatException,
    );
    expect(
      () => EpisodeRating.fromServer({}, double.nan),
      throwsFormatException,
    );
  });

  late AnimeWitcherAccountService account;
  late _Tokens tokens;
  late List<RequestOptions> requests;
  final episode = target('series|episode-12')!;
  bool noEpisode = false;
  int? own;

  Future<void> restore(String uid) async {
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
        documentId: 'profile-$uid',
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
    noEpisode = false;
    own = null;
    final dio = Dio()
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (req, handler) {
            requests.add(req);
            Object response = <String, dynamic>{};
            if (req.path.endsWith('documents:batchGet')) {
              final paths = (req.data as Map)['documents'] as List;
              response = jsonEncode([
                if (own == null)
                  {'missing': paths.last}
                else
                  {
                    'found': {
                      'name': paths.last,
                      'fields': FirestoreValueCodec.encodeFields({'rate': own}),
                    },
                  },
                if (noEpisode)
                  {'missing': paths.first}
                else
                  {
                    'found': {
                      'name': paths.first,
                      'fields': FirestoreValueCodec.encodeFields({
                        'rate': {'star1': 3, 'star4': 1},
                      }),
                    },
                  },
              ]);
            }
            handler.resolve(
              Response(requestOptions: req, statusCode: 200, data: response),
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
    'reads only the distribution and my rate in one signed-in request',
    () async {
      await restore('me');
      own = 4;
      final owner = account.animeLibrarySessionIdentity!;
      final result = await account.loadEpisodeRating(episode, owner: owner);
      expect(result.selected, 4);
      expect(result.percent(1), 75);
      expect(result.percent(4), 25);
      final read = requests.single;
      expect(read.headers['Authorization'], 'Bearer token-me');
      final body = read.data as Map;
      expect(body['documents'], [
        endsWith('/documents/anime_list/series/episodes/episode-12'),
        endsWith(
          '/documents/anime_list/series/episodes/episode-12/rates/profile-me',
        ),
      ]);
      expect(body['mask'], {
        'fieldPaths': ['rate'],
      });
      own = null;
      expect(
        (await account.loadEpisodeRating(episode, owner: owner)).selected,
        isNull,
      );
      noEpisode = true;
      await expectLater(
        account.loadEpisodeRating(episode, owner: owner),
        throwsFormatException,
      );
    },
  );

  test(
    'casts and replaces one personal rate with server time, deletes only mine',
    () async {
      await restore('me');
      final owner = account.animeLibrarySessionIdentity!;
      for (final vote in [5, 3]) {
        await account.saveEpisodeRating(episode, owner: owner, rating: vote);
        final request = requests.last;
        expect(request.method, 'POST');
        expect(request.path, endsWith('/documents:commit'));
        expect(request.headers['Authorization'], 'Bearer token-me');
        final write = ((request.data as Map)['writes'] as List).single as Map;
        expect(write.containsKey('updateMask'), isFalse);
        final update = write['update'] as Map;
        expect(
          update['name'],
          endsWith(
            '/documents/anime_list/series/episodes/episode-12/rates/profile-me',
          ),
        );
        expect(update['fields'], {
          'rate': {'integerValue': '$vote'},
        });
        expect(write['updateTransforms'], [
          {'fieldPath': 'date', 'setToServerValue': 'REQUEST_TIME'},
        ]);
      }
      await account.saveEpisodeRating(episode, owner: owner, rating: null);
      expect(requests, hasLength(3));
      expect(requests.last.method, 'DELETE');
      expect(
        requests.last.path,
        endsWith(
          '/documents/anime_list/series/episodes/episode-12/rates/profile-me',
        ),
      );
    },
  );

  test(
    'rejected input, a different profile or a new session never votes',
    () async {
      await restore('me');
      final owner = account.animeLibrarySessionIdentity!;
      expect(
        () => account.saveEpisodeRating(episode, owner: owner, rating: 0),
        throwsRangeError,
      );
      for (final uid in ['someone', 'me']) {
        await restore(uid);
        await expectLater(
          account.saveEpisodeRating(episode, owner: owner, rating: 5),
          throwsA(isA<AnimeWitcherAccountException>()),
        );
        await expectLater(
          account.loadEpisodeRating(episode, owner: owner),
          throwsA(isA<AnimeWitcherAccountException>()),
        );
      }
      expect(requests, isEmpty);
    },
  );
}

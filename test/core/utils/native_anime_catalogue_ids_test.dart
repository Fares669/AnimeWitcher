import 'dart:convert';

import 'package:animewitcher/core/account/animewitcher_comment_models.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/utils/native_anime_catalogue_ids.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/memory_storage_service.dart';

String _route(String id, Map<String, dynamic> hints) => Uri(
  scheme: 'https',
  host: 'animewitcher.com',
  path: '/watch/$id',
  queryParameters: {'aw_data': jsonEncode(hints)},
).toString();

Map<String, dynamic> _document({Object? mal, Object? anilist}) => {
  'name': {'stringValue': 'عنوان المصدر'},
  'story': {'stringValue': 'الوصف الأصلي'},
  if (mal != null) 'mal_id': {'stringValue': '$mal'},
  if (anilist != null) 'aniList_id': {'integerValue': '$anilist'},
};

void main() {
  test(
    'native raw numeric fields prove only their own unambiguous namespace',
    () {
      expect(
        verifyNativeAnimeCatalogueIds(
          {'mal_id': '501'},
          {'aniList_id': 201, 'malId': 501},
        ),
        (aniListId: 201, malId: 501, hasAmbiguousIds: false),
      );
      expect(
        verifyNativeAnimeCatalogueIds({'name': 'AniList 201'}, {}),
        isNull,
      );
      expect(
        verifyNativeAnimeCatalogueIds({'mal_id': 'maybe 501'}, {}),
        isNull,
      );
      expect(verifyNativeAnimeCatalogueIds({'mal_id': 2147483648}, {}), isNull);
      expect(
        verifyNativeAnimeCatalogueIds(
          {'malId': 501, 'aniList_id': 201},
          {'malID': 502},
        ),
        (aniListId: 201, malId: null, hasAmbiguousIds: true),
      );
      expect(
        verifyNativeAnimeCatalogueIds({
          'malId': 501,
          'aniList_id': 'unverified',
        }, {}),
        (aniListId: null, malId: 501, hasAmbiguousIds: true),
      );
    },
  );

  test('resolved native IDs ignore route hints and survive only warm same-item copies', () async {
    final dio = Dio();
    addTearDown(dio.close);
    var requests = 0;
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          requests++;
          handler.reject(DioException(requestOptions: options));
        },
      ),
    );
    final provider = AnimeWitcherNativeProvider(
      dio,
      SettingsRepository(MemoryStorageService()),
    );
    final url = _route('synopsis-fixture', {'mal_id': 999, 'anilist_id': 909});
    provider.prepareDetailsBatch(
      url,
      Future.value(_document(mal: 501, anilist: 201)),
    );
    final resolved = await provider.getDetails(url);
    expect(resolved.provider, animeWitcherNativeProviderId);
    expect(resolved.url, url);
    expect(resolved.description, 'الوصف الأصلي');
    expect(resolved.nativeCatalogueIds, (
      aniListId: 201,
      malId: 501,
      hasAmbiguousIds: false,
    ));

    final urlWithNewHints = _route('synopsis-fixture', {
      'mal_id': 888,
      'anilist_id': 808,
    });
    final warm = await provider.getDetails(urlWithNewHints);
    expect(warm.url, urlWithNewHints);
    expect(warm.nativeCatalogueIds, resolved.nativeCatalogueIds);
    expect(warm.copyWith().nativeCatalogueIds, warm.nativeCatalogueIds);
    expect(
      warm
          .copyWith(url: 'https://animewitcher.com/watch/other')
          .nativeCatalogueIds,
      isNull,
    );
    expect(warm.copyWith(provider: 'anime3rb').nativeCatalogueIds, isNull);

    final serialized = warm.toJson();
    expect(serialized, isNot(contains('nativeCatalogueIds')));
    final restored = MultimediaItem.fromJson({
      ...serialized,
      'nativeCatalogueIds': {'aniListId': 201, 'malId': 501},
    });
    expect(restored.nativeCatalogueIds, isNull);
    expect(restored.url, warm.url);
    expect(restored.description, 'الوصف الأصلي');
    expect(requests, 0);
  });

  test('native documents without IDs cannot promote route hints or permissive legacy values', () async {
    final dio = Dio();
    addTearDown(dio.close);
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          handler.reject(DioException(requestOptions: options));
          fail('A prepared catalogue fixture should need no network');
        },
      ),
    );
    final provider = AnimeWitcherNativeProvider(
      dio,
      SettingsRepository(MemoryStorageService()),
    );
    final missing = _route('no-official-id', {'mal_id': 999, 'anilistId': 909});
    provider.prepareDetailsBatch(missing, Future.value(_document()));
    final first = await provider.getDetails(missing);
    expect(
      first.artworkLookupMalId,
      999,
      reason: 'Existing artwork hint remains untouched',
    );
    expect(first.nativeCatalogueIds, isNull);

    final malformed = _route('invalid-official-id', {'mal_id': 999});
    provider.prepareDetailsBatch(
      malformed,
      Future.value(_document(mal: 'hint 501')),
    );
    final second = await provider.getDetails(malformed);
    expect(
      second.artworkLookupMalId,
      501,
      reason: 'Existing legacy parser remains intact',
    );
    expect(second.nativeCatalogueIds, isNull);
  });
}

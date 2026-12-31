import 'dart:async';

import 'package:animewitcher/core/account/animewitcher_comment_models.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/services/anilist_franchise_service.dart';
import 'package:animewitcher/features/details/presentation/details_franchise_works.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_poster_grid.dart';
import 'package:animewitcher/core/utils/franchise_works.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';

const _url = 'https://animewitcher.com/watch/anchor';
const _group = 'subtle franchise test';

Map<String, dynamic> _string(String value) => {'stringValue': value};

Map<String, dynamic> _member(
  String id,
  String title,
  String? date, {
  String type = 'مسلسل',
  String group = _group,
  bool hidden = false,
}) => {
  'document': {
    'name': 'projects/fixture/databases/(default)/documents/anime_list/$id',
    'fields': {
      'anime_id': _string('incorrect-old-id-$id'),
      'name': _string(title),
      'type': _string(type),
      'franchise_id': _string(group),
      'tags': {
        'arrayValue': {
          'values': [_string(hidden ? 'ecchi' : 'دراما')],
        },
      },
      'details': {
        'mapValue': {
          'fields': {if (date != null) 'start_date': _string(date)},
        },
      },
    },
  },
};

final class _Catalogue {
  _Catalogue({
    this.algoliaProjectsKey = false,
    this.documentHasKey = true,
    this.holdQuery,
  }) {
    final dio = Dio()
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (req, handler) async {
            final path = req.uri.path;
            Object body = <String, dynamic>{};
            var status = 200;
            if (path.endsWith('/indexes/series/anchor') ||
                path.endsWith('/indexes/series/same-franchise') ||
                path.endsWith('/indexes/series/other-franchise')) {
              algoliaReads++;
              final id = req.uri.pathSegments.last;
              body = {
                'name': id == 'anchor' ? 'March special' : id,
                'objectID': id,
                if (algoliaProjectsKey)
                  'franchise_id': id == 'other-franchise' ? 'other' : _group,
              };
            } else if (path.endsWith('/anime_list/anchor')) {
              documentReads++;
              body = {
                'fields': {
                  'name': _string('March special'),
                  if (documentHasKey) 'franchise_id': _string(_group),
                },
              };
            } else if (path.endsWith(':runQuery')) {
              queries.add(req.data as Map<String, dynamic>);
              final group = req.data['structuredQuery']['where']['fieldFilter']['value']['stringValue'] as String;
              queryGroups.add(group);
              final hold = holdQuery?.call(group);
              if (hold != null) await hold;
              status = fail ? 503 : (failedGroup == group ? 403 : 200);
              body = records;
            }
            handler.resolve(
              Response(requestOptions: req, statusCode: status, data: body),
            );
          },
        ),
      );
    provider = AnimeWitcherNativeProvider(
      dio,
      SettingsRepository(MemoryStorageService()),
      algoliaSearchApiKey: 'fixture-search-only',
      isEcchiHidden: () => hideEcchi,
    );
    addTearDown(dio.close);
  }
  final bool algoliaProjectsKey, documentHasKey;
  final Future<void> Function(String)? holdQuery;
  final queryGroups = <String>[];
  String? failedGroup;
  late final AnimeWitcherNativeProvider provider;
  final queries = <Map<String, dynamic>>[];
  var algoliaReads = 0, documentReads = 0;
  var hideEcchi = false, fail = false;
  var records = <Object>[
    _member('z-unknown', 'Unknown z', null),
    _member('november', 'November film', '2023-11-04', type: 'فيلم'),
    _member('anchor', 'March special', '2023-03-04', type: 'خاصة'),
    _member('b-same-date', 'Same date B', '2018-01-02'),
    _member('outside', 'Not this franchise', '2000-01-01', group: 'other'),
    _member('a-same-date', 'Same date A', '2018-01-02'),
    _member('oldest', 'Old OVA', '1999-10-20', type: 'اوفا'),
    _member('a-unknown', 'Unknown a', '2023-02-31'),
    _member('anchor', 'Repeat', '2023-03-04'),
    _member('filtered', 'Tagged', '2019-10-10', hidden: true),
    for (var n = 0; n < 8; n++)
      _member('extra-$n', 'Extra $n', '2024-01-0${n + 1}'),
    {'readTime': '2026-01-01T00:00:00Z'},
  ];
}

MultimediaItem _work(
  int id, {
  String? relation,
  String? date,
  String? provider,
}) {
  return MultimediaItem(
    title: 'Work $id',
    url: provider == null
        ? 'anilist-mal:$id'
        : 'https://animewitcher.com/watch/work-$id',
    posterUrl: '',
    provider: provider,
    relationType: relation,
    syncData: {'malId': '$id', if (date != null) franchiseStartDateKey: date},
  );
}

class _AniList extends AniListFranchiseService {
  _AniList(this.nodes) : super(Dio());
  final Map<int, AniListFranchiseNode> nodes;
  final reads = <int>[];
  @override
  Future<AniListFranchiseNode?> fetchByMalId(int malId) async {
    reads.add(malId);
    return nodes[malId];
  }
}

class _FallbackCatalog extends AnimeWitcherNativeProvider {
  _FallbackCatalog() : super(Dio(), SettingsRepository(MemoryStorageService()));
  final ids = <int>{};
  @override
  Future<Map<int, MultimediaItem>> resolveCatalogAnimeByMalIds(
    Iterable<int> rawIds,
  ) async {
    ids.addAll(rawIds);
    return {
      2: _work(2, provider: animeWitcherNativeProviderId),
      3: _work(3, provider: 'unrelated.external'),
      4: _work(404, provider: animeWitcherNativeProviderId),
      9: _work(9, provider: animeWitcherNativeProviderId),
    };
  }
}

void main() {
  for (final denied in [false, true]) {
    test('same pending franchise joins, unrelated group stays independent (denied=$denied)', () async {
      const same = 'https://animewitcher.com/watch/same-franchise';
      const other = 'https://animewitcher.com/watch/other-franchise';
      final firstStarted = Completer<void>();
      final release = Completer<void>();
      final f = _Catalogue(
        algoliaProjectsKey: true,
        holdQuery: (group) async {
          if (group != _group) return;
          if (!firstStarted.isCompleted) firstStarted.complete();
          await release.future;
        },
      )..failedGroup = denied ? _group : null;
      // This second route already knows its franchise, so once the first
      // query is held it will join before the unrelated cold route returns.
      await f.provider.getDetails(same);
      Future<void> verify(Future<List<MultimediaItem>?> result) => denied
          ? expectLater(result, throwsStateError)
          : result.then<void>((value) {
              expect(value!.map((item) => item.title), isNot(contains('Tagged')));
            });
      final first = verify(f.provider.getNativeFranchiseWorks(_url));
      await firstStarted.future.timeout(const Duration(seconds: 5));
      final second = verify(f.provider.getNativeFranchiseWorks(same));
      try {
        final unrelated = await f.provider.getNativeFranchiseWorks(other)
            .timeout(const Duration(seconds: 5));
        expect(unrelated?.map((item) => item.title), ['Not this franchise']);
        // Both consumers must use the live filter, not a shared mapped list.
        f.hideEcchi = true;
      } finally {
        release.complete();
      }
      await Future.wait<void>([first, second]);
      expect(f.queryGroups, [_group, 'other']);
      f.failedGroup = null;
      f.hideEcchi = false;
      final fresh = await f.provider.getNativeFranchiseWorks(_url);
      expect(fresh?.map((item) => item.title), contains('Tagged'));
      expect(f.queryGroups, [_group, 'other', _group]);
    });
  }

  test('explicit franchise refresh does not join or erase an older read', () async {
    const other = 'https://animewitcher.com/watch/other-franchise';
    final firstStarted = Completer<void>();
    final secondStarted = Completer<void>();
    final releaseFirst = Completer<void>();
    final releaseSecond = Completer<void>();
    var reads = 0;
    final f = _Catalogue(
      algoliaProjectsKey: true,
      holdQuery: (group) async {
        if (group != _group) return;
        if (++reads == 1) {
          firstStarted.complete();
          await releaseFirst.future;
        } else {
          if (!secondStarted.isCompleted) secondStarted.complete();
          await releaseSecond.future;
        }
      },
    );
    final older = f.provider.getNativeFranchiseWorks(_url);
    await firstStarted.future.timeout(const Duration(seconds: 5));
    f.provider.invalidateDetailCaches(_url);
    final newer = f.provider.getNativeFranchiseWorks(_url);
    try {
      await secondStarted.future.timeout(const Duration(seconds: 5));
      releaseFirst.complete();
      expect((await older)?.isNotEmpty, isTrue);
      // Once the older request completes, its cleanup cannot remove the newer
      // pending request. Change the fixture before allowing that response.
      f.records = [
        _member('updated', 'Refreshed work', '2026-01-01'),
        _member('outside', 'Not this franchise', '2000-01-01', group: 'other'),
      ];
      final joined = f.provider.getNativeFranchiseWorks(_url);
      await f.provider.getNativeFranchiseWorks(other)
          .timeout(const Duration(seconds: 5));
      releaseSecond.complete();
      for (final works in await Future.wait([newer, joined])) {
        expect(works?.map((item) => item.title), ['Refreshed work']);
      }
      expect(f.queryGroups, [_group, _group, 'other']);
    } finally {
      if (!releaseFirst.isCompleted) releaseFirst.complete();
      if (!releaseSecond.isCompleted) releaseSecond.complete();
    }
  });

  test('native exact group keeps full dates, duplicates, ties and undated works safe', () async {
    final f = _Catalogue()..hideEcchi = true;
    final works = (await f.provider.getNativeFranchiseWorks(_url))!;
    expect(works.map((item) => item.title), [
      'Old OVA',
      'Same date A',
      'Same date B',
      'March special',
      'November film',
      for (var n = 0; n < 8; n++) 'Extra $n',
      'Unknown a',
      'Unknown z',
    ]);
    expect(works[4].contentType, MultimediaContentType.movie);
    expect(works[3].url, _url);
    expect(works[4].syncData?[franchiseStartDateKey], '2023-11-04');
    expect(
      works.every((work) => work.provider == animeWitcherNativeProviderId),
      isTrue,
    );
    expect(f.documentReads, 1);
    final structuredQuery = Map<String, dynamic>.from(
      f.queries.single['structuredQuery'] as Map,
    );
    final select = structuredQuery.remove('select') as Map<String, dynamic>;
    expect(
      (select['fields'] as List<dynamic>).map((row) =>
          (row as Map<String, dynamic>)['fieldPath']),
      containsAll(['franchise_id', 'details', 'rating', 'poster']),
    );
    expect(structuredQuery, {
      'from': [
        {'collectionId': 'anime_list'},
      ],
      'where': {
        'fieldFilter': {
          'field': {'fieldPath': 'franchise_id'},
          'op': 'EQUAL',
          'value': {'stringValue': _group},
        },
      },
    });
  });

  test('confirmed missing group permits fallback, transport failure stays retryable', () async {
    final missing = _Catalogue(documentHasKey: false);
    expect(await missing.provider.getNativeFranchiseWorks(_url), isNull);
    expect(missing.queries, isEmpty);
    expect(
      await missing.provider.getNativeFranchiseWorks(
        'https://anime3rb.com/watch/anchor',
      ),
      isNull,
    );
    expect(missing.algoliaReads, 1);
    final f = _Catalogue(algoliaProjectsKey: true)..fail = true;
    await expectLater(
      f.provider.getNativeFranchiseWorks(_url),
      throwsStateError,
    );
    f.fail = false;
    expect(await f.provider.getNativeFranchiseWorks(_url), isNotEmpty);
    expect(f.documentReads, 0);
    expect(f.queries, hasLength(2));
  });

  test(
    'native URL aliases deduplicate without stealing another provider identity',
    () {
      final native = MultimediaItem(
        title: 'Native',
        url: _url,
        posterUrl: '',
        provider: animeWitcherNativeProviderId,
      );
      final alias = MultimediaItem(
        title: 'Alias',
        url: 'https://www.animewitcher.com/watch/anchor?aw_data=%7B%7D',
        posterUrl: '',
        provider: 'AnimeWitcher',
      );
      final external = MultimediaItem(
        title: 'External',
        url: _url,
        posterUrl: '',
        provider: 'anime3rb',
      );
      expect(franchiseWorkId(native), franchiseWorkId(alias));
      expect(franchiseWorkId(native), isNot(franchiseWorkId(external)));
      expect(orderFranchiseWorks([native, alias, external]), [
        external,
        native,
      ]);
      expect(franchiseAirDate('2023-02-31'), isNull);
      expect(franchiseAirDate('2023'), isNull);
      expect(
        franchiseAirDate('2023-11-04T12:00:00Z'),
        DateTime.utc(2023, 11, 4),
      );
    },
  );

  test(
    'fallback resolves only confirmed same-catalogue AniList identities',
    () async {
      final current = _work(1, provider: animeWitcherNativeProviderId);
      final aniList = _AniList({
        1: AniListFranchiseNode(
          item: _work(1, date: '2023-11-04'),
          related: [
            _work(2, relation: 'PREQUEL', date: '2023-03-04'),
            _work(3, relation: 'SIDE_STORY'),
            _work(4, relation: 'SEQUEL'),
            _work(9, relation: 'CHARACTER'),
            _work(10, relation: 'OTHER'),
          ],
        ),
        2: AniListFranchiseNode(
          item: _work(2),
          related: [_work(1, relation: 'SEQUEL')],
        ),
      });
      final catalog = _FallbackCatalog();
      final result = await resolveAniListFranchiseWorks(
        catalog: catalog,
        current: current,
        aniList: aniList,
        isCurrent: () => true,
      );
      expect(catalog.ids, {2, 3, 4});
      expect(aniList.reads, [1, 2, 4]);
      expect(result.map((work) => work.artworkLookupMalId), [2, 1]);
      expect(
        result.every((item) => item.provider == animeWitcherNativeProviderId),
        isTrue,
      );
    },
  );

  test(
    'preview never backfills at true ends and shows complete short franchises',
    () {
      final works = [
        for (var index = 1; index <= 8; index++)
          _work(index, provider: animeWitcherNativeProviderId),
      ];
      ExtraTabGridPreview preview(int at, {List<MultimediaItem>? list}) =>
          franchiseGridPreview(list ?? works, works[at], hasMore: false);
      expect(preview(0).items, works.take(3));
      expect(preview(3).items, works.sublist(1, 6));
      expect(preview(7).items, works.skip(5));
      expect(preview(7).showMore, isTrue);
      final short = preview(1, list: works.take(6).toList());
      expect(short.items, works.take(6));
      expect(short.showMore, isFalse);
    },
  );
}

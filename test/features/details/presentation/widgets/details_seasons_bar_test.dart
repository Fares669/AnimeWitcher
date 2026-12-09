import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/services/anilist_franchise_service.dart';
import 'package:animewitcher/core/services/anizip_service.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_seasons_bar.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

MultimediaItem _item(String url, {String? type, int? year}) => MultimediaItem(
  title: url,
  url: url,
  posterUrl: '',
  contentType: MultimediaContentType.anime,
  relationType: type,
  year: year,
);

class _CountedSpinItem extends MultimediaItem {
  _CountedSpinItem(
    String url, {
    required int year,
    required this.onRead,
    String? relation,
  }) : super(
         title: url,
         url: url,
         posterUrl: '',
         year: year,
         relationType: relation,
         contentType: MultimediaContentType.anime,
       );
  final void Function() onRead;

  @override
  String get url {
    onRead();
    return super.url;
  }
}

void main() {
  test(
    'wide spin-off graph keeps exact order without repeated URL walks',
    () async {
      var reads = 0;
      MultimediaItem item(String id, int year, [String? type]) =>
          _CountedSpinItem(
            id,
            year: year,
            relation: type,
            onRead: () => reads++,
          );
      final current = item('base', 1999);
      final starts = [
        for (var i = 0; i < 20; i++) item('s$i', 2000 + i, 'SPIN_OFF'),
      ];
      final children = [
        for (var i = 0; i < 180; i++) item('e$i', 2050 + i, 'SEQUEL'),
        item('s1', 2400, 'SEQUEL'),
      ];
      final requests = <String>[];
      final result = await walkSeasonsBar(
        current: current,
        related: starts,
        fetchRelated: (url) async {
          requests.add(url);
          return url == 's0' ? children : const [];
        },
      );
      final urlReads = reads;
      expect(requests, ['s0', for (var i = 0; i < 11; i++) 'e$i']);
      expect(result.map((entry) => entry.item.url), [
        'base',
        's0',
        for (var i = 0; i < 180; i++) 'e$i',
        's1',
        for (var i = 2; i < 20; i++) 's$i',
      ]);
      expect(
        result.where((entry) => entry.isCurrent).single.item,
        same(current),
      );
      if (const bool.fromEnvironment('AW_CYCLE0220_INSTRUMENTED')) {
        const stock = bool.fromEnvironment('AW_CYCLE0220_STOCK');
        expect(urlReads, stock ? greaterThan(30000) : lessThan(5000));
        debugPrint('DETAILS0220 franchise URL getter reads=$urlReads');
      }
    },
  );

  test(
    'wide franchise keeps discovered tail after exhausting fetch budget',
    () async {
      const count = 180;
      const budget = 12;
      final current = _item('root', year: 1999);
      final related = List.generate(
        count,
        (i) => _item('s$i', year: 2000 + i, type: 'SEQUEL'),
      );
      final requests = <String>[];
      final original = debugPrint;
      var visits = 0;
      debugPrint = (String? message, {int? wrapWidth}) {
        if (message == 'DETAILS0200_VISIT_QUEUE') visits++;
      };
      late final List<SeasonsBarEntry> entries;
      try {
        entries = await walkSeasonsBar(
          current: current,
          related: related,
          maxFetches: budget,
          fetchRelated: (url) async {
            requests.add(url);
            if (url == 's3') throw StateError('unavailable season');
            return const [];
          },
        );
      } finally {
        debugPrint = original;
      }
      expect(requests, [for (var i = 0; i < budget; i++) 's$i']);
      expect(entries.map((x) => x.item), [current, ...related]);
      expect(entries.where((x) => x.isCurrent).single.item, same(current));
      if (const bool.fromEnvironment('AW_CYCLE0200_INSTRUMENTED')) {
        const stock = bool.fromEnvironment('AW_CYCLE0200_STOCK');
        expect(visits, stock ? count + 1 : budget + 1);
        debugPrint('DETAILS0200 franchise queue visits=$visits');
      }
    },
  );

  test('season relabeling preserves unaffected entries and source order', () {
    const count = 24;
    final seasons = <SeasonsBarEntry>[
      for (var i = 1; i <= count; i++)
        SeasonsBarEntry(
          item: MultimediaItem(
            title: 'Franchise Season $i',
            url: 's$i',
            posterUrl: '',
            contentType: MultimediaContentType.anime,
            catalogType: 'مسلسل',
          ),
          isCurrent: i == 7,
          label: 'الموسم $i',
        ),
    ];
    final original = debugPrint;
    final allocations = <String>[];
    debugPrint = (String? message, {int? wrapWidth}) {
      if (message?.startsWith('DETAILS0201_ALLOC_') ?? false) {
        allocations.add(message!);
      }
    };
    final mappings = {for (var i = 1; i <= count; i++) 's$i': i};
    const stock = bool.fromEnvironment('AW_CYCLE0201_STOCK');
    try {
      final unchanged = applyAniZipSeasonNumbers(seasons, mappings);
      expect(unchanged.map((x) => x.label), seasons.map((x) => x.label));
      if (!stock) expect(unchanged, same(seasons));
      mappings['s7'] = 109;
      final changed = applyAniZipSeasonNumbers(seasons, mappings);
      expect(changed[6].label, 'الموسم 109');
      expect(changed[6].item, same(seasons[6].item));
      expect(changed[6].isCurrent, isTrue);
      for (var i = 0; i < count; i++) {
        if (i == 6) continue;
        expect(changed[i].label, seasons[i].label);
        if (!stock) expect(changed[i], same(seasons[i]));
      }
    } finally {
      debugPrint = original;
    }
    if (const bool.fromEnvironment('AW_CYCLE0201_INSTRUMENTED')) {
      expect(
        allocations.where((event) => event == 'DETAILS0201_ALLOC_LIST').length,
        stock ? 2 : 1,
      );
      expect(
        allocations.where((event) => event == 'DETAILS0201_ALLOC_ROW').length,
        stock ? 48 : 1,
      );
      debugPrint(
        'DETAILS0201 relabel allocations=${allocations.length} (lists plus rows)',
      );
    }
  });

  final current = _item('s2', year: 2022);

  test('no bar for a show with nothing in the same story', () {
    expect(seasonsBarEntries(current, const []), isEmpty);
    expect(
      seasonsBarEntries(current, [
        _item('spin', type: 'SPIN_OFF'),
        _item('alt', type: 'ALTERNATIVE_VERSION'),
      ]),
      isEmpty,
    );
  });

  test('before, the current one, after, then side stories', () {
    final entries = seasonsBarEntries(current, [
      _item('ova', type: 'SIDE_STORY', year: 2021),
      _item('s3', type: 'SEQUEL', year: 2024),
      _item('s1', type: 'PREQUEL', year: 2020),
      _item('spin', type: 'SPIN_OFF', year: 2023),
    ]);
    expect(entries.map((e) => e.item.url), ['s1', 's2', 's3', 'ova']);
    expect(entries.map((e) => e.isCurrent), [false, true, false, false]);
  });

  test('duplicates and the page itself are listed once', () {
    final entries = seasonsBarEntries(current, [
      _item('s1', type: 'PREQUEL'),
      _item('s1', type: 'PREQUEL'),
      _item('s2', type: 'SEQUEL'),
    ]);
    expect(entries.map((e) => e.item.url), ['s1', 's2']);
  });

  test('series are numbered as seasons; other types keep their name', () {
    MultimediaItem typed(String url, String type) =>
        MultimediaItem(title: url, url: url, posterUrl: '', catalogType: type);
    expect(
      seasonsBarLabels([
        typed('a', 'مسلسل'),
        typed('b', 'فيلم'),
        typed('c', 'مسلسل'),
        typed('d', 'اوفا'),
        typed('e', 'فيلم'),
      ]),
      ['الموسم 1', 'فيلم 1', 'الموسم 2', 'اوفا', 'فيلم 2'],
    );
  });

  test('season and part numbers come from the title', () {
    MultimediaItem s(String title, {String type = 'مسلسل'}) => MultimediaItem(
      title: title,
      url: title,
      posterUrl: '',
      catalogType: type,
    );
    expect(
      seasonsBarLabels([
        s('Tensei shitara Slime Datta Ken'),
        s('Tensei shitara Slime Datta Ken: Coleus no Yume', type: 'اوفا'),
        s('Tensei shitara Slime Datta Ken 2nd Season'),
        s('Tensei shitara Slime Datta Ken 2nd Season Part 2'),
        s('Tensei shitara Slime Datta Ken 3rd Season'),
        s('Tensei shitara Slime Datta Ken 4th Season'),
      ]),
      [
        'الموسم 1',
        'Coleus no Yume',
        'الموسم 2',
        'الموسم 2 - الجزء 2',
        'الموسم 3',
        'الموسم 4',
      ],
    );
    // No number in the title: count on from the season before.
    expect(
      seasonsBarLabels([
        s('Shingeki no Kyojin'),
        s('Shingeki no Kyojin Season 3'),
        s('Shingeki no Kyojin: The Final Season'),
        s('Shingeki no Kyojin: The Final Season Part 2'),
      ]),
      ['الموسم 1', 'الموسم 3', 'الموسم 4', 'الموسم 4 - الجزء 2'],
    );
  });

  test('AniZip parses TVDB season and episode mapping', () {
    final parsed = aniZipMappingFromJson(<String, dynamic>{
      'mappings': <String, dynamic>{'thetvdb_id': 267440},
      'episodes': <String, dynamic>{
        '1': <String, dynamic>{
          'tvdbShowId': 267440,
          'tvdbId': 7954365,
          'seasonNumber': 4,
          'episodeNumber': 1,
          'absoluteEpisodeNumber': 60,
        },
      },
    });

    expect(parsed, isNotNull);
    expect(parsed!.seasonNumber, 4);
    expect(parsed.episodeNumber, 1);
    expect(parsed.absoluteEpisodeNumber, 60);
    expect(parsed.tvdbShowId, 267440);
    expect(parsed.tvdbEpisodeId, 7954365);
    expect(parsed.tvdbMappingId, 267440);
  });

  test('AniZip missing episode mapping falls back to no enrichment', () {
    expect(
      aniZipMappingFromJson(<String, dynamic>{
        'mappings': <String, dynamic>{'thetvdb_id': 267440},
        'episodes': const <String, dynamic>{},
      }),
      isNull,
    );
  });

  test('AniZip season numbers win for AOT, Re:Zero, Mushoku and JoJo', () {
    MultimediaItem s(String url, String title) => MultimediaItem(
      title: title,
      url: url,
      posterUrl: '',
      catalogType: 'مسلسل',
    );

    expect(
      seasonsBarLabels(
        [
          s('aot-final', 'Attack on Titan: The Final Season'),
          s('aot-final-p2', 'Attack on Titan: The Final Season Part 2'),
        ],
        aniZipSeasonNumbers: const {'aot-final': 4, 'aot-final-p2': 4},
      ),
      ['الموسم 4', 'الموسم 4 - الجزء 2'],
    );

    expect(
      seasonsBarLabels(
        [
          s('rezero-s2', 'Re:ZERO -Starting Life in Another World- Season 2'),
          s(
            'rezero-s2-p2',
            'Re:ZERO -Starting Life in Another World- Season 2 Part 2',
          ),
        ],
        aniZipSeasonNumbers: const {'rezero-s2': 2, 'rezero-s2-p2': 2},
      ),
      ['الموسم 2', 'الموسم 2 - الجزء 2'],
    );

    expect(
      seasonsBarLabels(
        [
          s('mushoku', 'Mushoku Tensei: Jobless Reincarnation'),
          s('mushoku-c2', 'Mushoku Tensei: Jobless Reincarnation Cour 2'),
        ],
        aniZipSeasonNumbers: const {'mushoku': 1, 'mushoku-c2': 1},
      ),
      ['الموسم 1', 'الموسم 1 - الجزء 2'],
    );

    expect(
      seasonsBarLabels(
        [
          s('jojo-sc', "JoJo's Bizarre Adventure: Stardust Crusaders"),
          s(
            'jojo-egypt',
            "JoJo's Bizarre Adventure: Stardust Crusaders - Battle in Egypt",
          ),
        ],
        aniZipSeasonNumbers: const {'jojo-sc': 2, 'jojo-egypt': 2},
      ),
      ['الموسم 2', 'الموسم 2 - الجزء 2'],
    );
  });

  test('graph walk never searches the AnimeWitcher catalog by title', () async {
    MultimediaItem t(String url, String title, String type, {String? rel}) =>
        MultimediaItem(
          title: title,
          url: url,
          posterUrl: '',
          catalogType: type,
          relationType: rel,
        );
    final s1 = t('s1', 'Tensei shitara Slime Datta Ken', 'مسلسل');
    final entries = await walkSeasonsBar(
      current: s1,
      related: [
        t(
          's2',
          'Tensei shitara Slime Datta Ken 2nd Season',
          'مسلسل',
          rel: 'SEQUEL',
        ),
        t(
          'movie',
          'Tensei shitara Slime Datta Ken Movie: Guren no Kizuna-hen',
          'فيلم',
          rel: 'SIDE_STORY',
        ),
        t(
          'ova',
          'Tensei shitara Slime Datta Ken OVA',
          'اوفا',
          rel: 'SIDE_STORY',
        ),
      ],
      fetchRelated: (_) async => const [],
    );

    expect(entries.map((e) => e.item.url), ['s1', 's2', 'movie', 'ova']);
  });

  test('AniList relations preserve MAL ids, formats, and part titles', () {
    final parsed = aniListFranchiseNodeFromJson(<String, dynamic>{
      'id': 100,
      'idMal': 10,
      'format': 'TV',
      'title': <String, dynamic>{
        'english': 'Example',
        'romaji': 'Example',
        'native': 'مثال',
      },
      'synonyms': <String>['Example Season 1'],
      'startDate': <String, dynamic>{'year': 2024},
      'relations': <String, dynamic>{
        'edges': <Map<String, dynamic>>[
          <String, dynamic>{
            'relationType': 'SEQUEL',
            'node': <String, dynamic>{
              'id': 101,
              'idMal': 11,
              'format': 'TV',
              'title': <String, dynamic>{
                'english': 'Example Part Two',
                'romaji': 'Example Part Two',
              },
              'synonyms': <String>['Example Season 1 Part 2'],
              'startDate': <String, dynamic>{'year': 2024},
              'coverImage': <String, dynamic>{'large': 'https://img/11.jpg'},
            },
          },
          <String, dynamic>{
            'relationType': 'SIDE_STORY',
            'node': <String, dynamic>{
              'id': 102,
              'idMal': 12,
              'format': 'OVA',
              'title': <String, dynamic>{'romaji': 'Example OVA'},
              'synonyms': const <String>[],
              'startDate': <String, dynamic>{'year': 2025},
            },
          },
        ],
      },
    });

    expect(parsed, isNotNull);
    expect(parsed!.item.artworkLookupMalId, 10);
    expect(parsed.item.title, 'Example Season 1');
    expect(parsed.related.map((item) => item.artworkLookupMalId), [11, 12]);
    expect(parsed.related.first.title, 'Example Season 1 Part 2');
    expect(parsed.related.first.catalogType, 'مسلسل');
    expect(parsed.related.last.catalogType, 'اوفا');
    expect(parsed.related.last.relationType, 'SIDE_STORY');
  });

  test('entries carry their short name', () {
    final entries = seasonsBarEntries(current, [
      _item('s3', type: 'SEQUEL', year: 2024),
      _item('s1', type: 'PREQUEL', year: 2020),
    ]);
    expect(entries.map((e) => e.label), ['الموسم 1', 'الموسم 2', 'الموسم 3']);
  });

  test('an unknown stored style falls back to cards', () {
    expect(SeasonsBarStyle.fromName(null), SeasonsBarStyle.cards);
    expect(SeasonsBarStyle.fromName('pills'), SeasonsBarStyle.pills);
    expect(SeasonsBarStyle.fromName('tabs'), SeasonsBarStyle.cards);
  });

  group('walking the franchise', () {
    // Bungou Stray Dogs as the catalog relates it: each season names only
    // its neighbours, and the movie and OVA hang off season two.
    final graph = <String, List<MultimediaItem>>{
      's1': [_item('s2', type: 'SEQUEL', year: 2016)],
      's2': [
        _item('s1', type: 'PREQUEL', year: 2016),
        _item('s3', type: 'SEQUEL', year: 2019),
        _item('ova', type: 'SIDE_STORY', year: 2017),
        _item('movie', type: 'SIDE_STORY', year: 2018),
      ],
      's3': [
        _item('s2', type: 'PREQUEL', year: 2016),
        _item('s4', type: 'SEQUEL', year: 2023),
      ],
      's4': [_item('s3', type: 'PREQUEL', year: 2019)],
      'ova': [_item('s2', type: 'PARENT', year: 2016)],
    };
    Future<List<MultimediaItem>> fetch(String url) async => graph[url] ?? [];

    test('season one shows every season, not only season two', () async {
      final entries = await walkSeasonsBar(
        current: _item('s1', year: 2016),
        related: graph['s1']!,
        fetchRelated: fetch,
      );
      expect(entries.map((e) => e.item.url), [
        's1',
        's2',
        's3',
        's4',
        'ova',
        'movie',
      ]);
      expect(entries.first.isCurrent, isTrue);
    });

    test('a side story walks from its parent', () async {
      final entries = await walkSeasonsBar(
        current: _item('ova', year: 2017),
        related: graph['ova']!,
        fetchRelated: fetch,
      );
      expect(entries.map((e) => e.item.url), [
        's1',
        's2',
        's3',
        's4',
        'ova',
        'movie',
      ]);
      expect(entries.where((e) => e.isCurrent).single.item.url, 'ova');
    });

    test('a season that fails to answer shortens the bar only', () async {
      final entries = await walkSeasonsBar(
        current: _item('s1', year: 2016),
        related: graph['s1']!,
        fetchRelated: (url) async =>
            url == 's3' ? throw Exception('offline') : graph[url] ?? [],
      );
      expect(entries.map((e) => e.item.url), [
        's1',
        's2',
        's3',
        'ova',
        'movie',
      ]);
    });

    test('a spin-off series shows the main seasons first', () async {
      MultimediaItem titled(String url, String title, {String? type}) =>
          MultimediaItem(
            title: title,
            url: url,
            posterUrl: '',
            contentType: MultimediaContentType.anime,
            relationType: type,
          );
      final spinOffGraph = <String, List<MultimediaItem>>{
        ...graph,
        's1': [titled('s2', 'Bungou Stray Dogs 2nd Season', type: 'SEQUEL')],
        'wan': [
          titled('wan2', 'Bungou Stray Dogs Wan! 2', type: 'SEQUEL'),
          titled('s1', 'Bungou Stray Dogs', type: 'PARENT'),
        ],
        'wan2': [titled('wan', 'Bungou Stray Dogs Wan!', type: 'PREQUEL')],
      };
      final entries = await walkSeasonsBar(
        current: titled('wan2', 'Bungou Stray Dogs Wan! 2'),
        related: spinOffGraph['wan2']!,
        fetchRelated: (url) async => spinOffGraph[url] ?? [],
      );
      expect(entries.map((e) => e.item.url), [
        's1',
        's2',
        's3',
        's4',
        'wan',
        'wan2',
        'ova',
        'movie',
      ]);
      expect(entries.map((e) => e.label).take(6), [
        'الموسم 1',
        'الموسم 2',
        'الموسم 3',
        'الموسم 4',
        'Wan!',
        'Wan! 2',
      ]);
      expect(entries.where((e) => e.isCurrent).single.item.url, 'wan2');

      // The main series names Wan! as a spin-off; its seasons must show
      // from a main season's page too, not only from Wan!'s own.
      final withSpinOffLink = <String, List<MultimediaItem>>{
        ...spinOffGraph,
        's1': [
          ...spinOffGraph['s1']!,
          titled('wan', 'Bungou Stray Dogs Wan!', type: 'SPIN_OFF'),
        ],
      };
      final fromSeason3 = await walkSeasonsBar(
        current: titled('s3', 'Bungou Stray Dogs 3rd Season'),
        related: withSpinOffLink['s3']!,
        fetchRelated: (url) async => withSpinOffLink[url] ?? [],
      );
      expect(fromSeason3.map((e) => e.item.url), [
        's1',
        's2',
        's3',
        's4',
        'wan',
        'wan2',
        'ova',
        'movie',
      ]);
      expect(fromSeason3.where((e) => e.isCurrent).single.item.url, 's3');
    });

    test('the walk stops after its fetch budget', () async {
      var calls = 0;
      await walkSeasonsBar(
        current: _item('s0'),
        related: [_item('s1', type: 'SEQUEL')],
        fetchRelated: (url) async {
          calls++;
          final n = int.parse(url.substring(1));
          return [_item('s${n + 1}', type: 'SEQUEL')];
        },
        maxFetches: 5,
      );
      expect(calls, 5);
    });
  });

  test('relation types are matched whatever their case', () {
    final entries = seasonsBarEntries(current, [_item('s3', type: 'sequel')]);
    expect(entries.map((e) => e.item.url), ['s2', 's3']);
  });
}

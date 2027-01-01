import 'dart:convert';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';

const _mangaCardMaskStock = bool.fromEnvironment('AW_MANGA_CARD_MASK_STOCK');

typedef _WireSection = (String, String, String, int, bool);
const _sections = <_WireSection>[
  ('آخر الأخبار', 'news', 'news', 110, true),
  ('الأكثر شهرة هذا الموسم', 'anime', 'series_fav_count_desc', 40, false),
  ('المانجا الأكثر مشاهدة', 'manga', 'manga_views_desc', 80, true),
  ('أكمل المشاهدة', 'continue_watching', '', 20, true),
  ('مميز هذا الموسم', 'carousel', 'series_fav_count_desc', 10, true),
  ('حلقات جديدة', 'anime_recent', 'recent', 30, true),
  ('فصول جديدة', 'manga_recent', 'recent_manga', 50, true),
  ('آخر الأعمال المضافة', 'anime', 'series_date_created', 60, true),
  ('الأنميات الأكثر مشاهدة', 'anime', 'series', 70, true),
  ('الانميشن الاكثر مشاهدة', 'anime', 'most_watched_animations', 90, true),
  ('الشخصيات الأكثر شعبية', 'characters', 'characters', 100, true),
];
Object _str(String value) => {'stringValue': value};

Map<String, dynamic> _wire(Iterable<_WireSection> sections) => {
  'fields': {
    'sections': {
      'arrayValue': {
        'values': [
          for (final (title, type, index, order, enabled) in sections)
            {
              'mapValue': {
                'fields': {
                  'title': _str(title),
                  'type': _str(type),
                  if (index.isNotEmpty) 'index_name': _str(index),
                  'order': {'integerValue': '$order'},
                  'hits_per_page': {'integerValue': '10'},
                  'enabled': {'booleanValue': enabled},
                },
              },
            },
        ],
      },
    },
  },
};

class _Backend {
  _Backend({bool modern = true}) {
    final dio = Dio();
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (request, handler) {
          final path = request.uri.path;
          requests.add(path);
          var status = 200;
          var data = <String, dynamic>{};
          if (path.endsWith('/Settings/home_sections2')) {
            if (modern) {
              data = _wire(_sections);
            } else {
              status = 404;
            }
          } else if (path.endsWith('/Settings/home_sections')) {
            data = _wire([('حلقات جديدة', 'recent', 'recent', 1, true)]);
          } else if (path.endsWith('/Settings/constants')) {
            data = {
              'fields': {
                'search_settings': {
                  'mapValue': {
                    'fields': {
                      'app_id_v3': _str('FIXTURE'),
                      'api_key': _str('fixture-search-key'),
                      'is_search_active': {'booleanValue': true},
                    },
                  },
                },
              },
            };
          } else if (path.endsWith('/manga_views_desc/query')) {
            mangaParams.add((request.data as Map)['params'].toString());
            data = {
              'hits': [
                {'name': 'Popular Manga', 'objectID': 'ranked-manga'},
              ],
              'nbPages': 3,
            };
          } else if (path.endsWith('/characters/query')) {
            data = {
              'hits': [
                {'name': 'Rank Two', 'objectID': 'two', 'likes': 32},
                {'name': 'Rank One', 'objectID': 'one', 'likes': 82},
                {'name': 'Duplicate', 'objectID': 'one', 'likes': 90},
              ],
              'nbPages': 1,
            };
          } else if (path.endsWith('/query')) {
            final index = request.uri.pathSegments[2];
            data = {
              'hits': [
                {'name': 'Card for $index', 'objectID': 'series-$index'},
              ],
              'nbPages': 3,
            };
          }
          handler.resolve(
            Response(requestOptions: request, statusCode: status, data: data),
          );
        },
      ),
    );
    provider = AnimeWitcherNativeProvider(
      dio,
      SettingsRepository(MemoryStorageService()),
    );
  }
  final requests = <String>[];
  final mangaParams = <String>[];
  late final AnimeWitcherNativeProvider provider;
}

void main() {
  test(
    'native Home uses v2 order and skips hidden or separately fetched slots',
    () async {
      final b = _Backend();
      final layout = await b.provider.getHomeLayoutSections();
      expect(layout.map((section) => section.id), [
        'featured',
        'continue_watching',
        'recent',
        'manga_recent',
        'recently_added',
        'most_viewed_anime',
        'most_viewed_manga',
        'most_watched_animation',
        'popular_characters',
        'news',
      ]);
      final data = await b.provider.getOfficialHomeMedia(
        includeSection: (id) => !{'featured', 'recently_added'}.contains(id),
      );
      expect(data.keys, [
        'حلقات جديدة',
        'الأنميات الأكثر مشاهدة',
        'المانجا الأكثر مشاهدة',
        'الانميشن الاكثر مشاهدة',
      ]);
      final manga = data['المانجا الأكثر مشاهدة']!.single;
      expect(manga.contentType, MultimediaContentType.manga);
      expect(manga.url, endsWith('/manga/ranked-manga'));
      expect(
        b.requests.where((path) => path.endsWith('home_sections2')),
        hasLength(1),
      );
      expect(
        b.requests.where((path) => path.endsWith('home_sections')),
        isEmpty,
      );
      for (final hidden in [
        'series_date_created',
        'series_fav_count_desc',
        'recent_manga',
        'characters',
      ]) {
        expect(
          b.requests.where((path) => path.endsWith('$hidden/query')),
          isEmpty,
        );
      }
      final page = await b.provider.getHomeSectionPage(
        'المانجا الأكثر مشاهدة',
        offset: 10,
        limit: 10,
      );
      expect(page.nextOffset, 20);
      expect(page.hasMore, isTrue);
      expect(b.mangaParams.last, contains('page=1'));
      final params = Uri.splitQueryString(b.mangaParams.last);
      if (_mangaCardMaskStock) {
        expect(params.containsKey('attributesToRetrieve'), isFalse);
      } else {
        expect(jsonDecode(params['attributesToRetrieve']!), const [
          'objectID', 'manga_id', 'mangaId', 'id', 'path',
          'name', 'manga_name', 'title', 'type', 'manga_type',
          'english_title', 'englishTitle', 'name_english', 'manga_name_english',
          'mangalek_page_url', 'mangalekPageUrl',
          'mal_id', 'malId', 'aniList_id', 'anilist_id', 'anilistId',
          'details', 'rating', 'poster',
          'image', 'poster_uri', 'posterUrl', 'poster_url', 'cover_uri', 'coverUrl',
          'detailsState', 'statictes', 'status', 'state', 'year', 'tags',
          'story', 'story_ar',
        ]);
      }
    },
  );
  test(
    'character rail preserves the source identity and ranks by likes',
    () async {
      final b = _Backend();
      final characters = await b.provider.getPopularHomeCharacters();
      expect(characters.map((character) => character.id), ['one', 'two']);
      expect(characters.map((character) => character.likes), [82, 32]);
    },
  );
  test(
    'uses the older public layout when the new document is missing',
    () async {
      final b = _Backend(modern: false);
      final layout = await b.provider.getHomeLayoutSections();
      expect(layout.single.id, 'recent');
      expect(
        b.requests
            .where((path) => path.contains('home_sections'))
            .map((path) => path.split('/').last),
        ['home_sections2', 'home_sections'],
      );
    },
  );
}

import 'dart:collection';
import 'dart:convert';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_manga_mapping.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

const _stock = bool.fromEnvironment('AW_MANGA_MAP_STOCK');

class _MeteredMap extends MapBase<String, Object?> {
  _MeteredMap(this.valuesByKey);
  final Map<String, Object?> valuesByKey;
  int copiedEntries = 0;
  @override
  Object? operator [](Object? key) => valuesByKey[key];
  @override
  bool containsKey(Object? key) => valuesByKey.containsKey(key);
  @override
  int get length => valuesByKey.length;
  @override
  Iterable<String> get keys sync* {
    for (final key in valuesByKey.keys) {
      copiedEntries++;
      yield key;
    }
  }
  @override
  Iterable<MapEntry<String, Object?>> get entries sync* {
    for (final entry in valuesByKey.entries) {
      copiedEntries++;
      yield entry;
    }
  }
  @override
  void forEach(void Function(String, Object?) action) {
    for (final entry in valuesByKey.entries) {
      copiedEntries++;
      action(entry.key, entry.value);
    }
  }
  @override
  void operator []=(String key, Object? value) => throw UnsupportedError('Read-only input');
  @override
  Object? remove(Object? key) => throw UnsupportedError('Read-only input');
  @override
  void clear() => throw UnsupportedError('Read-only input');
}

class _LegacyKey {
  _LegacyKey(this.name);
  final String name;
  @override
  String toString() => name;
}

void main() {
  test('manga mapping avoids repeated source and nested details enumerations, preserves exact output', () {
    var enumerationCount = 0;
    var minimumStockCount = 0;
    var candidateCount = 0;
    final snapshots = <Map<String, dynamic>>[];
    for (var i = 0; i < 500; i++) {
      final name = _MeteredMap({'ar': '!عنوان $i', 'en': 'English $i'});
      final story = _MeteredMap({'ar': '<p>Arabic &amp; story $i</p>', 'en': 'English story'});
      final poster = _MeteredMap({'large': 'https://fixture.invalid/$i.webp', 'medium': 'https://fixture.invalid/medium.webp'});
      final rating = _MeteredMap({'rate': 8.2, 'num': 5});
      final localizedTag = _MeteredMap({'ar': 'خيال'});
      final tags = <Object?>['أكشن', localizedTag, 'أكشن', ''];
      final details = _MeteredMap({
        'year': 'not a year', 'release_year': 2020,
        'state': 'مكتمل', 'status': 'مستمر',
        'english_title': 'Masked canonical', 'englishTitle': 'Masked secondary',
        'name_english': 'Nested third alias',
        'mal_mean': 8.4, 'mal_num_scoring_users': 11, 'mal_rank': 123,
        'aniList_mean': 77, 'aniList_num_scoring_users': 4, 'aniList_rank': 88,
      });
      final otherNames = <String>['  Alias  A  ', 'Alias A', 'عنوان $i', 'Alias,B'];
      final source = _MeteredMap({
        'objectID': 'm-$i', 'name': name, 'story': story,
        'poster': poster, 'rating': rating, 'details': details, 'tags': tags,
        'type': 'مانهوا', 'year': '2021', 'mal_id': 1000 + i,
        'aniList_id': 2000 + i, 'mangalek_page_url': 'https://fixture.invalid/manga/$i',
        'english_title': null, 'englishTitle': '   ', 'manga_name_english': 'Later alias',
        'state': null, 'status': 'قادم', 'detailsState': null, 'statictes': 'منتهي',
        'other_names': otherNames,
        for (var j = 0; j < 20; j++) 'fixture_metadata_$j': 'unused $j',
      });
      final item = mapAnimeWitcherMangaHit(source, includeReferenceDetails: true);
      expect(item.title, 'عنوان $i');
      expect(item.contentType, MultimediaContentType.manga);
      expect(item.url, 'https://animewitcher.com/manga/m-$i');
      expect(item.posterUrl, 'https://fixture.invalid/$i.webp');
      expect(item.description, 'Arabic & story $i');
      expect(item.year, 2020);
      expect(item.status, ShowStatus.completed);
      expect(item.syncData?['awState'], 'قادم');
      expect(item.syncData?['englishTitle'], 'Nested third alias');
      expect(item.syncData?['awMalScore'], '8.4');
      expect(item.syncData?['awScore'], '8.2');
      expect(item.syncData?['awMalRank'], '123');
      expect(item.syncData?['awAniListScore'], '77');
      expect(item.syncData?['awOtherNames'], 'Alias A\nAlias,B');
      expect(item.tags, ['أكشن', 'خيال']);
      final metered = [source, details, name, story, poster, rating, localizedTag];
      enumerationCount += metered.fold<int>(0, (sum, map) => sum + map.copiedEntries);
      minimumStockCount += 3 * source.length + 3 * details.length +
          name.length + story.length + poster.length + rating.length + localizedTag.length;
      candidateCount += metered.fold<int>(0, (sum, map) => sum + map.length);
      if (_stock) {
        expect(source.copiedEntries, greaterThanOrEqualTo(3 * source.length));
        expect(details.copiedEntries, 3 * details.length);
      } else {
        for (final map in metered) {
          expect(map.copiedEntries, map.length);
        }
      }
      snapshots.add(item.toJson());
      tags.clear(); otherNames.clear();
      name.valuesByKey['ar'] = 'changed';
      poster.valuesByKey['large'] = 'changed';
      details.valuesByKey['name_english'] = 'changed';
      expect(item.title, 'عنوان $i');
      expect(item.posterUrl, 'https://fixture.invalid/$i.webp');
      expect(item.tags, ['أكشن', 'خيال']);
      expect(item.syncData?['englishTitle'], 'Nested third alias');
      expect(item.syncData?['awOtherNames'], 'Alias A\nAlias,B');
    }
    expect(enumerationCount, _stock ? greaterThanOrEqualTo(minimumStockCount) : candidateCount);
    final digest = sha256.convert(utf8.encode(jsonEncode(snapshots)));
    debugPrint('MANGA_MAP_FIXTURE stock=$_stock rows=500 enumerated_entries=$enumerationCount stock_minimum=$minimumStockCount candidate_expected=$candidateCount json_sha=$digest');
  });

  test('manga mapping preserves explicit null, blank, localized and malformed alias precedence', () {
    MultimediaItem project(Map<String, Object?> fields, Object? details) => mapAnimeWitcherMangaHit({'objectID': 'test', 'name': 'Title', 'details': details, ...fields});
    final details = {'state': 'مكتمل', 'status': 'مستمر', 'english_title': 'Nested canonical', 'englishTitle': 'Nested alternative'};
    final defaultState = project({'state': 'قادم'}, details);
    expect(defaultState.status, ShowStatus.completed);
    expect(defaultState.syncData?['awState'], 'قادم');
    final explicitNull = project({'detailsState': null, 'statictes': 'مستمر', 'status': 'قادم', 'english_title': null}, details);
    expect(explicitNull.status, ShowStatus.ongoing);
    expect(explicitNull.syncData?['englishTitle'], 'Nested alternative');
    final explicitBlank = project({'detailsState': '  ', 'status': 'قادم', 'english_title': ' ', 'englishTitle': null}, details);
    expect(explicitBlank.status, ShowStatus.upcoming);
    expect(explicitBlank.syncData?.containsKey('englishTitle'), isFalse);
    final localized = project({'detailsState': {'ar': ' ', 'en': 'Finished'}, 'status': 'قادم'}, details);
    expect(localized.status, ShowStatus.completed);
    final nestedBlank = project({}, {'state': ' ', 'status': 'مكتمل'});
    expect(nestedBlank.status, ShowStatus.ongoing);
    expect(nestedBlank.syncData?['awState'], 'مكتمل');
    final nestedNull = project({}, {'state': null, 'status': 'مكتمل'});
    expect(nestedNull.status, ShowStatus.completed);
    expect(project({'status': 'قادم'}, 'malformed').status, ShowStatus.upcoming);
    expect(project({'status': 'قادم'}, 42).status, ShowStatus.upcoming);

    final legacy = mapAnimeWitcherMangaHit({
      'objectID': 'legacy',
      'name': <Object?, Object?>{_LegacyKey('ar'): 'اسم قديم', 'en': 'Name'},
      'poster': <Object?, Object?>{_LegacyKey('large'): 'https://fixture.invalid/legacy.webp'},
      'details': <Object?, Object?>{
        _LegacyKey('status'): 'قادم', 'status': 'مكتمل',
        _LegacyKey('state'): null, _LegacyKey('year'): 2023,
        _LegacyKey('english_title'): 'Legacy English',
      },
      'rating': <Object?, Object?>{_LegacyKey('rate'): 7.5},
      'tags': <Object?>[<Object?, Object?>{_LegacyKey('ar'): 'خيال'}],
    });
    expect(legacy.title, 'اسم قديم');
    expect(legacy.posterUrl, 'https://fixture.invalid/legacy.webp');
    expect(legacy.status, ShowStatus.completed);
    expect(legacy.year, 2023);
    expect(legacy.tags, ['خيال']);
    expect(legacy.syncData?['awState'], 'مكتمل');
    expect(legacy.syncData?['awScore'], '7.5');
    expect(legacy.syncData?['englishTitle'], 'Legacy English');
    final recent = mapAnimeWitcherRecentMangaHit({
      'manga_id': 'legacy', 'manga_name': 'Recent manga', 'chapter_id': 'c12',
      'chapter_name': <Object?, Object?>{_LegacyKey('ar'): '  ', _LegacyKey('en'): '  12 &amp; special  '},
      'poster_uri': 'https://fixture.invalid/recent.webp',
    });
    expect(recent?.chapter.name, '  12 &amp; special  ');
    expect(recent?.manga.title, 'Recent manga');
    final digest = sha256.convert(utf8.encode(jsonEncode([defaultState, explicitNull, explicitBlank, localized, nestedBlank, nestedNull, legacy, recent?.manga].map((item) => item?.toJson()).toList())));
    debugPrint('MANGA_MAP_EDGE_FIXTURE stock=$_stock json_sha=$digest');
  });

  test('overlay retains default equality even for custom typed maps', () {
    LinkedHashMap<String, Object?> insensitive(Map<String, Object?> values) =>
        LinkedHashMap<String, Object?>(
          equals: (a, b) => a.toLowerCase() == b.toLowerCase(),
          hashCode: (key) => key.toLowerCase().hashCode,
        )..addAll(values);
    final source = insensitive({
      'objectID': 'custom', 'name': 'Custom',
      'POSTER_URI': 'https://fixture.invalid/custom.webp',
      'STATE': 'قادم', 'DETAILSSTATE': null,
      'ENGLISH_TITLE': 'Uppercase source alias ignored in spread',
      'details': insensitive({
        'STATE': 'قادم', 'status': 'مكتمل',
        'ENGLISH_TITLE': 'Uppercase details alias ignored in normalized map',
        'englishTitle': 'Nested alternative',
      }),
    });
    final item = mapAnimeWitcherMangaHit(source);
    expect(item.posterUrl, 'https://fixture.invalid/custom.webp');
    expect(item.status, ShowStatus.completed);
    expect(item.syncData?['awState'], 'مكتمل');
    expect(item.syncData?['englishTitle'], 'Nested alternative');
  });
}

import 'dart:collection';
import 'dart:convert';

import 'package:animewitcher/features/search/data/recent_searches.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../support/memory_storage_service.dart';

import 'package:flutter_test/flutter_test.dart';

class _RecentReads extends ListBase<String> {
  final entries = [
    'Naruto',
    for (var index = 0; index < 11; index++) 'Title $index',
  ];
  int reads = 0;

  @override
  int get length => entries.length;

  @override
  set length(int value) => throw UnsupportedError('read-only');

  @override
  String operator [](int index) {
    reads++;
    return entries[index];
  }

  @override
  void operator []=(int index, String value) =>
      throw UnsupportedError('read-only');
}

class _RecentFixture extends RecentSearches {
  _RecentFixture(this.entries);
  final _RecentReads entries;

  @override
  List<String> build() => entries;
}

class _RecentStorage extends MemoryStorageService {
  int writes = 0;

  @override
  Future<void> setString(String key, String? value) async {
    if (key == RecentSearches.storageKey) writes++;
    await super.setString(key, value);
  }
}

void main() {
  test('repeated latest exact search avoids rescanning its history', () {
    final entries = _RecentReads();
    final storage = _RecentStorage();
    final container = ProviderContainer(
      overrides: [
        recentSearchesProvider.overrideWith(() => _RecentFixture(entries)),
        storageServiceProvider.overrideWithValue(storage),
      ],
    );
    addTearDown(container.dispose);
    final recent = container.read(recentSearchesProvider.notifier);
    for (var n = 0; n < 8; n++) {
      recent.record('  Naruto  ');
    }
    debugPrint(
      'NAV0705 repeat_submits=8 history_reads=${entries.reads} storage_writes=${storage.writes}',
    );
    expect(entries.reads, 8);
    expect(storage.writes, 0);
    expect(container.read(recentSearchesProvider), same(entries));
    recent.record('  NARUTO  ');
    expect(container.read(recentSearchesProvider).first, 'NARUTO');
    expect(container.read(recentSearchesProvider), hasLength(12));
    expect(storage.writes, 1);
  });

  group('recording a search', () {
    test('puts the newest first', () {
      var list = <String>[];
      list = withRecentSearch(list, 'One Piece');
      list = withRecentSearch(list, 'Mao');
      expect(list, <String>['Mao', 'One Piece']);
    });

    test('trims what it stores', () {
      expect(withRecentSearch(const <String>[], '  Mao  '), <String>['Mao']);
    });

    test('a repeat moves up instead of appearing twice', () {
      final list = withRecentSearch(<String>[
        'Mao',
        'One Piece',
        'Bleach',
      ], 'One Piece');
      expect(list, <String>['One Piece', 'Mao', 'Bleach']);
    });

    test('the same search in different capitals is the same search', () {
      // Two entries differing only in case read as a bug, and Arabic-keyboard
      // users switch layouts mid-title often enough for this to show up.
      final list = withRecentSearch(<String>['One Piece'], 'one piece');
      expect(list, <String>['one piece'], reason: 'kept as last typed');
      expect(list, hasLength(1));
    });

    test('an empty submit leaves the list alone', () {
      const existing = <String>['Mao'];
      expect(withRecentSearch(existing, ''), same(existing));
      expect(withRecentSearch(existing, '   '), same(existing));
    });

    test('keeps at most the cap, dropping the oldest', () {
      var list = <String>[];
      for (var i = 1; i <= recentSearchesMax + 3; i++) {
        list = withRecentSearch(list, 'anime $i');
      }
      expect(list, hasLength(recentSearchesMax));
      expect(list.first, 'anime ${recentSearchesMax + 3}');
      expect(list.contains('anime 1'), isFalse);
      expect(list.contains('anime 2'), isFalse);
    });

    test('a repeat near the end survives a full list', () {
      var list = <String>[];
      for (var i = 1; i <= recentSearchesMax; i++) {
        list = withRecentSearch(list, 'anime $i');
      }
      // 'anime 1' is the oldest; searching it again should save it, not
      // push it out.
      list = withRecentSearch(list, 'anime 1');
      expect(list.first, 'anime 1');
      expect(list, hasLength(recentSearchesMax));
    });
  });

  group('removing', () {
    test('takes out the one asked for, case aside', () {
      expect(
        withoutRecentSearch(<String>['Mao', 'One Piece'], 'one piece'),
        <String>['Mao'],
      );
    });

    test('an unknown entry changes nothing', () {
      const existing = <String>['Mao'];
      expect(withoutRecentSearch(existing, 'Bleach'), <String>['Mao']);
      expect(withoutRecentSearch(existing, '  '), same(existing));
    });
  });

  group('reading what was stored', () {
    test('round-trips', () {
      final list = withRecentSearch(
        withRecentSearch(const <String>[], 'Mao'),
        'One Piece',
      );
      expect(parseRecentSearches(jsonEncode(list)), list);
    });

    test('nothing stored is an empty list, not a crash', () {
      expect(parseRecentSearches(null), isEmpty);
      expect(parseRecentSearches(''), isEmpty);
      expect(parseRecentSearches('   '), isEmpty);
    });

    test('a shape it does not recognise is ignored', () {
      expect(parseRecentSearches('not json'), isEmpty);
      expect(parseRecentSearches('{"a":1}'), isEmpty);
      expect(parseRecentSearches('[1, 2, 3]'), isEmpty);
    });

    test('skips blanks and duplicates inside stored data', () {
      expect(
        parseRecentSearches('["Mao", "", "  ", "mao", "One Piece"]'),
        <String>['Mao', 'One Piece'],
      );
    });

    test('honours the cap even if more was stored', () {
      final many = <String>[for (var i = 0; i < 50; i++) 'anime $i'];
      expect(
        parseRecentSearches(jsonEncode(many)),
        hasLength(recentSearchesMax),
      );
    });
  });
}

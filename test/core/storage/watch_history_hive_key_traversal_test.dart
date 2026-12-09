import 'dart:io';

import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';

void main() {
  test(
    'watch history keeps Hive order, legacy winners, and episode progress',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'aw-history-keys-',
      );
      addTearDown(() async {
        await Hive.close();
        await directory.delete(recursive: true);
      });
      Hive.init(directory.path);
      final box = await Hive.openBox<dynamic>(StorageService.kHistoryBox);
      const canonical = 'https://animewitcher.com/watch/fixture';
      const external = 'https://fixture.invalid/external?keep=%2F';
      const episode = 'https://fixture.invalid/episode';
      final rows = <dynamic, dynamic>{
        'z-alias-first-inserted': {
          'title': 'Alias loses timestamp tie',
          'url': 'https://www.animewitcher.com/watch/%66ixture?episode=20',
          'timestamp': '400',
          'position': 999,
        },
        'EP_$episode': {
          'title': 'Episode must not appear',
          'url': canonical,
          'timestamp': 900,
          'position': 86,
          'duration': 100,
        },
        'non-map-row': 'legacy scalar',
        canonical: {
          'title': 'Canonical winner',
          'url': canonical,
          'timestamp': 400.9,
          'position': 40,
          'duration': 100,
          'completed': true,
        },
        'aaa-older-alias': {
          'title': 'Older alias loses',
          'url': 'https://ANIMEWITCHER.com/watch/unused/../fixture',
          'timestamp': 399,
        },
        7: {
          'title': 'Legacy integer key',
          'url': '   ',
          'timestamp': '405',
          'completed': false,
        },
        'legacy-no-url': {
          'title': 'Legacy missing URL',
          'timestamp': 'not numeric',
        },
        for (var index = 35; index >= 0; index--)
          'tie-key-${index.toString().padLeft(2, '0')}': {
            'title': 'Tie $index',
            'url': '$external&title=$index',
            'timestamp': 200,
            'position': index,
          },
        ' external with spaces ': {
          'title': 'External URL',
          'url': '  $external  ',
          'timestamp': 500,
        },
      };
      await box.putAll(rows);
      expect(
        box.keys,
        orderedEquals([
          for (var index = 0; index < box.length; index++) box.keyAt(index),
        ]),
      );
      await box
          .close(); // Compare decoded Hive data, including int/string keys.

      final storage = StorageService();
      await storage.initHistory();
      final expected = <Map<String, dynamic>>[
        Map<String, dynamic>.from(rows[7] as Map),
        {
          ...Map<String, dynamic>.from(rows[' external with spaces '] as Map),
          'url': external,
        },
        Map<String, dynamic>.from(rows[canonical] as Map),
        Map<String, dynamic>.from(rows['legacy-no-url'] as Map),
        for (var index = 0; index <= 35; index++)
          Map<String, dynamic>.from(
            rows['tie-key-${index.toString().padLeft(2, '0')}'] as Map,
          ),
      ];
      // The older alias established the native slot before the missing-URL
      // and equal-timestamp rows. Sorting the old key order also pins Dart's
      // existing tie ordering, rather than assuming List.sort is stable.
      int timestamp(Map<String, dynamic> row) {
        final value = row['timestamp'];
        return value is num ? value.toInt() : int.tryParse('$value') ?? 0;
      }

      expected.sort((a, b) => timestamp(b).compareTo(timestamp(a)));

      final first = storage.getWatchHistory();
      expect(first, equals(expected));
      expect(storage.getWatchHistory(), same(first));
      expect(
        Hive.box<dynamic>(StorageService.kHistoryBox)
            .get('EP_$episode')['position'],
        86,
      );

      // Normal application-facing sync invalidates the snapshot and still
      // preserves all flags, progress, and ordering.
      await storage.markHistoryItemSynced(
        canonical,
        accountUid: 'fixture-user',
        syncedAt: 1234,
      );
      final refreshed = storage.getWatchHistory();
      expect(refreshed, isNot(same(first)));
      expect(
        refreshed.map((row) => row['title']),
        first.map((row) => row['title']),
      );
      final current = refreshed.singleWhere((row) => row['url'] == canonical);
      expect(current['position'], 40);
      expect(current['completed'], true);
      expect(current['animeWitcherSyncedUid'], 'fixture-user');
      expect(current['animeWitcherSyncedAt'], 1234);
      expect(
        first.singleWhere((row) => row['url'] == canonical),
        isNot(contains('animeWitcherSyncedUid')),
      );
      expect(
        Hive.box<dynamic>(StorageService.kHistoryBox)
            .get('EP_$episode')['position'],
        86,
      );
    },
  );
}

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';

const _native = 'com.fares669.animewitcher.native';

MultimediaItem _item(String id, {String provider = _native}) => MultimediaItem(
  title: id,
  url: 'https://animewitcher.com/watch/$id',
  posterUrl: '',
  contentType: MultimediaContentType.anime,
  provider: provider,
);

void main() {
  test('reads only known native IDs in 30-card timing batches, caches and expires', () async {
    final dio = Dio();
    addTearDown(() => dio.close(force: true));
    var clock = DateTime.utc(2026, 12, 29, 8);
    final deadline = clock.add(const Duration(hours: 2));
    final requests = <List<String>>[];
    var omitLast = false;
    var hidden = true;
    dio.interceptors.add(InterceptorsWrapper(onRequest: (options, handler) {
      expect(options.uri.path, endsWith('/documents:batchGet'));
      final names = List<String>.from(options.data['documents'] as List);
      final ids = names.map((name) => name.split('/').last).toList();
      expect(ids.length, lessThanOrEqualTo(30));
      expect(names, everyElement(contains('/documents/anime_list/')));
      requests.add(ids);
      final mask = List<String>.from(options.data['mask']['fieldPaths'] as List);
      expect(mask, containsAll(['nextEpTimeInSec', 'details.nextEpTimeInSec', 'details.state']));
      expect(mask, isNot(contains(anyOf('episode', 'latest_episode', 'poster', 'name'))));
      handler.resolve(Response<dynamic>(
        requestOptions: options,
        data: [
          for (final (i, id) in ids.indexed.toList().reversed)
            if (!(id == 'unreturned' && omitLast))
              if (id == 'id31' || id == 'completed' || id == 'hidden')
              {
                'found': {
                  'name': names[i],
                  'fields': {
                    'details': {
                      'mapValue': {
                        'fields': {
                          'state': {'stringValue': id == 'completed' ? 'مكتمل' : 'مستمر'},
                          'nextEpTimeInSec': {
                            'integerValue': '${deadline.millisecondsSinceEpoch ~/ 1000}',
                          },
                        },
                      },
                    },
                    if (id == 'hidden') 'tags': {
                      'arrayValue': {
                        'values': [
                          {'stringValue': 'Ecchi'},
                        ],
                      },
                    },
                  },
                },
              }
            else
              {'missing': names[i]},
        ],
      ));
    }));
    final source = AnimeWitcherNativeProvider(
      dio,
      SettingsRepository(MemoryStorageService()),
      isEcchiHidden: () => hidden,
    );
    final items = [
      for (var i = 1; i <= 31; i++) _item('id$i'),
      _item('completed'),
      _item('hidden'),
      _item('id31'),
      _item('unrelated', provider: 'anime3rb'),
    ];
    DateTime now() => clock;
    await source.refreshUpcomingAiring(items, now: now);
    expect(requests.map((batch) => batch.length), [30, 3]);
    expect(source.hasCompleteUpcomingAiring(items, now: clock), isTrue);
    final upcoming = source.cachedUpcomingAiring(items, now: clock);
    expect(upcoming.single.title, 'id31');
    expect(upcoming.single.nextAiring!.episode, 0);
    hidden = false;
    expect(source.cachedUpcomingAiring(items, now: clock).map((item) => item.title), [
      'hidden', 'id31',
    ]);

    clock = clock.add(const Duration(minutes: 4));
    await source.refreshUpcomingAiring(items, now: now);
    expect(requests, hasLength(2));

    clock = clock.add(const Duration(minutes: 17));
    await source.refreshUpcomingAiring(items, now: now);
    expect(requests, hasLength(4));
    expect(source.cachedUpcomingAiring(items, now: deadline), isEmpty);

    omitLast = true;
    final partial = [_item('unreturned')];
    await source.refreshUpcomingAiring(partial, now: now);
    expect(source.hasCompleteUpcomingAiring(partial, now: clock), isFalse);
    await source.refreshUpcomingAiring(partial, now: now);
    expect(requests, hasLength(5), reason: 'Missing response body backs off');
    clock = clock.add(const Duration(minutes: 2));
    omitLast = false;
    await source.refreshUpcomingAiring(partial, now: now);
    expect(requests, hasLength(6));
    expect(source.hasCompleteUpcomingAiring(partial, now: clock), isTrue);
  });
}

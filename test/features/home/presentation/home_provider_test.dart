import 'dart:async';
import 'dart:convert';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/core/account/animewitcher_comment_models.dart'
    show animeWitcherNativeProviderId;
import 'package:animewitcher/features/settings/presentation/general_settings_provider.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/home/presentation/home_provider.dart';
import 'package:animewitcher/features/home/presentation/home_state.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';

class _FakeHomeSource extends AnimeWitcherProvider {
  _FakeHomeSource({this.homeDelay = Duration.zero});

  Duration homeDelay;
  int homeCalls = 0;
  int displayedYear = 2025;

  @override
  String get packageName => 'fake.home';

  @override
  String get name => 'Fake';

  @override
  String get mainUrl => 'https://example.test';

  @override
  String get version => '1';

  @override
  List<String> get languages => const <String>['ar'];

  @override
  Set<ProviderType> get supportedTypes => const {ProviderType.anime};

  @override
  Future<Map<String, List<MultimediaItem>>> getHome() async {
    homeCalls += 1;
    if (homeDelay > Duration.zero) {
      await Future<void>.delayed(homeDelay);
    }
    return <String, List<MultimediaItem>>{
      'الحلقات الجديدة': <MultimediaItem>[
        MultimediaItem(
          title: 'First',
          year: displayedYear,
          url: 'https://example.test/first',
          posterUrl: '',
        ),
      ],
    };
  }

  @override
  Future<List<MultimediaItem>> search(
    String query, {
    CancelToken? cancelToken,
  }) async {
    return const <MultimediaItem>[];
  }

  @override
  Future<MultimediaItem> getDetails(String url) async {
    return MultimediaItem(title: 'Details', url: url, posterUrl: '');
  }

  @override
  Future<List<StreamResult>> loadStreams(String url) async {
    return const <StreamResult>[];
  }
}

class _CountingRegistrySource extends _FakeHomeSource {
  _CountingRegistrySource(this.packageName, this.manga);
  @override
  final String packageName;
  final bool manga;
  int capabilityReads = 0;
  int mangaCalls = 0;

  @override
  Set<ProviderType> get supportedTypes {
    capabilityReads++;
    return manga ? const {ProviderType.manga} : const {ProviderType.anime};
  }

  @override
  Future<MangaLatestChapterPage> getLatestMangaPage({
    int offset = 0,
    int limit = 30,
  }) async {
    mangaCalls++;
    return const MangaLatestChapterPage(
      items: [],
      nextOffset: 0,
      hasMore: false,
    );
  }
}

class _DeferredHomeManga extends _CountingRegistrySource {
  _DeferredHomeManga() : super('fixture.manga', true);

  final pages = <Completer<MangaLatestChapterPage>>[];

  @override
  Future<MangaLatestChapterPage> getLatestMangaPage({
    int offset = 0,
    int limit = 30,
  }) {
    final response = Completer<MangaLatestChapterPage>();
    pages.add(response);
    return response.future;
  }

  void finish({List<MangaLatestChapter> items = const []}) {
    pages.last.complete(
      MangaLatestChapterPage(
        items: items,
        nextOffset: items.length,
        hasMore: false,
      ),
    );
  }
}

class _Registry extends ExtensionManager {
  _Registry(this.providers);
  final List<AnimeWitcherProvider> providers;
  @override
  List<AnimeWitcherProvider> build() => providers;
}

class _SnapshotCountingStorage extends MemoryStorageService {
  int snapshotWrites = 0;

  @override
  Future<void> setString(String key, String? value) async {
    if (key.startsWith('home_snapshot_')) snapshotWrites++;
    await super.setString(key, value);
  }
}

class _EmptyManager extends ExtensionManager {
  @override
  List<AnimeWitcherProvider> build() => [];
}

class _DeferredHomeSource extends _FakeHomeSource {
  final home = Completer<Map<String, List<MultimediaItem>>>();

  @override
  Future<Map<String, List<MultimediaItem>>> getHome() => home.future;
}

class _DeferredNewsSource extends _FakeHomeSource {
  final news = Completer<ProviderNewsPage>();

  @override
  String get packageName => 'fake.deferred.news';

  @override
  Future<ProviderNewsPage> getHomeNewsPage({int offset = 0, int limit = 10}) =>
      news.future;
}

class _SteppedNewsSource extends _FakeHomeSource {
  final news = <Completer<ProviderNewsPage>>[];

  @override
  Future<ProviderNewsPage> getHomeNewsPage({int offset = 0, int limit = 10}) {
    final request = Completer<ProviderNewsPage>();
    news.add(request);
    return request.future;
  }
}

class _SwitchableActiveProvider extends ActiveProvider {
  _SwitchableActiveProvider(this.initial);
  final AnimeWitcherProvider initial;

  @override
  AnimeWitcherProvider? build() => initial;

  @override
  Future<void> set(AnimeWitcherProvider? provider) async => state = provider;
}

Future<void> _flush() async {
  await Future<void>.delayed(Duration.zero);
  await Future<void>.delayed(Duration.zero);
}

void main() {
  test('Home without a Manga rail counts no empty-branch callback', () async {
    final active = _FakeHomeSource();
    final ignored = _DeferredHomeManga();
    final container = ProviderContainer(
      overrides: [
        activeProviderProvider.overrideWithValue(active),
        mangaHasOwnTabProvider.overrideWithValue(true),
        storageServiceProvider.overrideWithValue(MemoryStorageService()),
        extensionManagerProvider.overrideWith(() => _Registry([ignored])),
      ],
    );
    addTearDown(container.dispose);
    final home = container.read(homeDataProvider.notifier);
    await _flush();
    final initial = active.homeCalls;
    final samples = <int>[];
    for (var i = 0; i < 9; i++) {
      var scheduled = 0;
      await runZoned(
        () async {
          await home.fetch(keepCurrent: true);
          await _flush();
        },
        zoneSpecification: ZoneSpecification(
          scheduleMicrotask: (self, parent, zone, callback) {
            scheduled++;
            parent.scheduleMicrotask(zone, callback);
          },
        ),
      );
      samples.add(scheduled);
    }
    final calls = active.homeCalls - initial;
    final actual = container.read(homeDataProvider) as HomeSuccess;
    expect(actual.latestManga, isEmpty);
    expect(actual.data.values.single.single.title, 'First');
    expect(ignored.pages, isEmpty);
    expect(calls, 9);
    expect(samples.toSet(), hasLength(1));
    debugPrint(
      'NAV0701 home_requests=$calls manga_requests=${ignored.pages.length} '
      'microtasks=${samples.join(",")}',
    );
  });

  test('empty optional Manga pages do not republish unchanged Home', () async {
    final source = _FakeHomeSource();
    final manga = _DeferredHomeManga();
    final container = ProviderContainer(
      overrides: [
        activeProviderProvider.overrideWithValue(source),
        mangaHasOwnTabProvider.overrideWithValue(false),
        storageServiceProvider.overrideWithValue(MemoryStorageService()),
        extensionManagerProvider.overrideWith(() => _Registry([manga])),
      ],
    );
    addTearDown(container.dispose);
    final home = container.read(homeDataProvider.notifier);
    await _flush();
    manga.finish();
    await _flush();
    var publishes = 0;
    final sub = container.listen(homeDataProvider, (_, next) {
      if (next is HomeSuccess) publishes++;
    });
    addTearDown(sub.close);
    final initialRequests = manga.pages.length;
    for (var attempt = 0; attempt < 9; attempt++) {
      await home.fetch(keepCurrent: true);
      manga.finish();
      await _flush();
      final current = container.read(homeDataProvider) as HomeSuccess;
      expect(current.latestManga, isEmpty);
      expect(current.data.values.single.single.title, 'First');
    }
    final requests = manga.pages.length - initialRequests;
    debugPrint('NAV0698 manga_requests=$requests home_publishes=$publishes');
    expect(requests, 9);
    expect(publishes, 9);
  });

  test(
    'an empty Manga response still clears a previously shown Home rail',
    () async {
      final manga = _DeferredHomeManga();
      final container = ProviderContainer(
        overrides: [
          activeProviderProvider.overrideWithValue(_FakeHomeSource()),
          mangaHasOwnTabProvider.overrideWithValue(false),
          storageServiceProvider.overrideWithValue(MemoryStorageService()),
          extensionManagerProvider.overrideWith(() => _Registry([manga])),
        ],
      );
      addTearDown(container.dispose);
      final home = container.read(homeDataProvider.notifier);
      await _flush();
      manga.finish(
        items: [
          MangaLatestChapter(
            manga: MultimediaItem(
              title: 'Previously shown manga',
              url: 'manga',
              posterUrl: '',
            ),
            chapter: const MangaChapter(
              id: '1',
              mangaId: 'manga',
              url: 'chapter',
              name: 'Chapter 1',
            ),
          ),
        ],
      );
      await _flush();
      HomeSuccess shown() => container.read(homeDataProvider) as HomeSuccess;
      expect(shown().latestManga.single.manga.title, 'Previously shown manga');
      await home.fetch(keepCurrent: true);
      expect(shown().latestManga, hasLength(1));
      manga.finish();
      await _flush();
      expect(shown().latestManga, isEmpty);
    },
  );

  test(
    'Home chooses the first alternate manga source with one traversal',
    () async {
      final active = _FakeHomeSource();
      final sources = [
        for (var index = 0; index < 6; index++)
          _CountingRegistrySource('alternate.$index', index == 2 || index == 4),
      ];
      final container = ProviderContainer(
        overrides: [
          activeProviderProvider.overrideWithValue(active),
          mangaHasOwnTabProvider.overrideWithValue(false),
          storageServiceProvider.overrideWithValue(MemoryStorageService()),
          extensionManagerProvider.overrideWith(() => _Registry(sources)),
        ],
      );
      addTearDown(container.dispose);
      final home = container.read(homeDataProvider.notifier);
      await _flush();
      active.homeCalls = 0;
      for (final source in sources) {
        source.capabilityReads = source.mangaCalls = 0;
      }
      await home.fetch();
      expect(active.homeCalls, 1);
      expect(sources.map((source) => source.mangaCalls), [0, 0, 1, 0, 0, 0]);
      final reads = sources.fold(
        0,
        (total, source) => total + source.capabilityReads,
      );
      debugPrint('NAV0685 fallback_capability_reads=$reads');
      expect(reads, 6);
    },
  );

  test(
    'Home still prefers the native manga source over its first alternate',
    () async {
      final sources = [
        _CountingRegistrySource('alternate', true),
        _CountingRegistrySource('not-manga', false),
        _CountingRegistrySource(animeWitcherNativeProviderId, true),
        _CountingRegistrySource('unvisited', true),
      ];
      final container = ProviderContainer(
        overrides: [
          activeProviderProvider.overrideWithValue(_FakeHomeSource()),
          mangaHasOwnTabProvider.overrideWithValue(false),
          storageServiceProvider.overrideWithValue(MemoryStorageService()),
          extensionManagerProvider.overrideWith(() => _Registry(sources)),
        ],
      );
      addTearDown(container.dispose);
      container.read(homeDataProvider);
      await _flush();
      expect(sources.map((source) => source.mangaCalls), [0, 0, 1, 0]);
      expect(sources.map((source) => source.capabilityReads), [1, 1, 1, 0]);
    },
  );

  test('Home writes a snapshot only when serialized rows change', () async {
    final source = _FakeHomeSource();
    final storage = _SnapshotCountingStorage();
    final container = ProviderContainer(
      overrides: [
        activeProviderProvider.overrideWithValue(source),
        extensionManagerProvider.overrideWith(_EmptyManager.new),
        storageServiceProvider.overrideWithValue(storage),
      ],
    );
    addTearDown(container.dispose);
    container.listen(homeDataProvider, (_, _) {});
    await _flush();
    expect(storage.snapshotWrites, 1);
    final home = container.read(homeDataProvider.notifier);
    for (var i = 0; i < 10; i++) {
      await home.fetch(keepCurrent: true);
    }
    expect(storage.snapshotWrites, 1);
    // Year is not used by MultimediaItem.operator==. It must still be written.
    source.displayedYear = 2026;
    await home.fetch(keepCurrent: true);
    expect(storage.snapshotWrites, 2);
    expect(
      storage.getString('home_snapshot_${source.packageName}'),
      contains('"year":2026'),
    );
  });

  test(
    'Home snapshot keeps exact legacy JSON and warm restored rows',
    () async {
      final source = _DeferredHomeSource();
      final storage = _SnapshotCountingStorage();
      ProviderContainer makeContainer(AnimeWitcherProvider active) =>
          ProviderContainer(
            overrides: [
              activeProviderProvider.overrideWithValue(active),
              extensionManagerProvider.overrideWith(_EmptyManager.new),
              storageServiceProvider.overrideWithValue(storage),
            ],
          );
      final rows = <String, List<MultimediaItem>>{
        'الحلقات الجديدة': List.unmodifiable([
          MultimediaItem(
            title: 'جديد "新" 🎬',
            url: 'https://example.test/first?from=%2F',
            posterUrl: 'https://example.test/poster.png',
            year: 2026,
            syncData: {'external': 'fixture', 'اسم': 'اسم آخر'},
            tags: ['خيال', '冒険'],
            cast: [
              Actor(
                name: 'الممثل',
                voiceActor: Actor(name: 'الصوت'),
              ),
            ],
            nextAiring: NextAiring(episode: 12, unixTime: 1750000000),
            publishedAt: DateTime.utc(2025, 5, 5),
          ),
        ]),
        'قسم فارغ': const [],
        'اختيارات': [
          MultimediaItem(
            title: 'ترشيح',
            url: 'https://example.test/second',
            posterUrl: '',
            score: 7.5,
          ),
        ],
      };
      final legacy = jsonEncode(<String, dynamic>{
        'rows': <String, dynamic>{
          for (final entry in rows.entries)
            entry.key: entry.value.map((item) => item.toJson()).toList(),
        },
      });

      final initial = makeContainer(source);
      addTearDown(initial.dispose);
      initial.listen(homeDataProvider, (_, _) {});
      source.home.complete(rows);
      await _flush();
      final key = 'home_snapshot_${source.packageName}';
      expect(storage.getString(key), legacy);
      expect(storage.snapshotWrites, 1);

      // Re-open with the same storage and a provider whose network page has
      // not returned. Persisted shelf order and rich card data are still ready.
      final waiting = _DeferredHomeSource();
      final restarted = makeContainer(waiting);
      addTearDown(restarted.dispose);
      final restored = restarted.read(homeDataProvider) as HomeSuccess;
      expect(restored.data.keys, orderedEquals(rows.keys));
      expect(restored.data['قسم فارغ'], isEmpty);
      final card = restored.data['الحلقات الجديدة']!.single;
      expect(card.title, rows.values.first.single.title);
      expect(card.syncData, rows.values.first.single.syncData);
      expect(card.cast!.single.voiceActor!.name, 'الصوت');
      expect(card.nextAiring!.episode, 12);
      expect(restored.data['اختيارات']!.single.score, 7.5);
      expect(storage.snapshotWrites, 1);
    },
  );

  test('empty Home news does not publish an identical visible state', () async {
    final source = _SteppedNewsSource();
    final container = ProviderContainer(
      overrides: [
        activeProviderProvider.overrideWithValue(source),
        extensionManagerProvider.overrideWith(_EmptyManager.new),
        storageServiceProvider.overrideWithValue(MemoryStorageService()),
      ],
    );
    addTearDown(container.dispose);
    final successes = <HomeSuccess>[];
    container.listen(homeDataProvider, (_, next) {
      if (next is HomeSuccess) successes.add(next);
    });
    final home = container.read(homeDataProvider.notifier);
    await _flush();
    const empty = ProviderNewsPage(items: [], nextOffset: 0, hasMore: false);
    source.news.single.complete(empty);
    await _flush();
    for (var i = 0; i < 10; i++) {
      await home.fetch(keepCurrent: true);
      source.news.last.complete(empty);
      await _flush();
    }
    debugPrint(
      'NAV0671 news_requests=${source.news.length} '
      'success_notifications=${successes.length}',
    );
    expect(source.news, hasLength(11));
    expect(successes, hasLength(11));

    await home.fetch(keepCurrent: true);
    source.news.last.complete(
      const ProviderNewsPage(
        items: [NewsItem(id: '1', title: 'Fresh', imageUrl: '')],
        nextOffset: 1,
        hasMore: false,
      ),
    );
    await _flush();
    expect(
      (container.read(homeDataProvider) as HomeSuccess).news.single.title,
      'Fresh',
    );
    await home.fetch(keepCurrent: true);
    source.news.last.complete(empty);
    await _flush();
    expect((container.read(homeDataProvider) as HomeSuccess).news, isEmpty);
  });

  test('a news response after home disposal is ignored', () async {
    final source = _DeferredNewsSource();
    final container = ProviderContainer(
      overrides: [
        activeProviderProvider.overrideWithValue(source),
        extensionManagerProvider.overrideWith(_EmptyManager.new),
      ],
    );
    container.listen<HomeState>(homeDataProvider, (_, _) {});
    await _flush();
    expect(container.read(homeDataProvider), isA<HomeSuccess>());
    container.dispose();

    source.news.complete(
      const ProviderNewsPage(items: [], nextOffset: 0, hasMore: false),
    );
    await _flush();
  });

  for (final unavailable in [false, true]) {
    test(
      'old provider news cannot replace the current home (unavailable=$unavailable)',
      () async {
        final source = _DeferredNewsSource();
        final container = ProviderContainer(
          overrides: [
            activeProviderProvider.overrideWith(
              () => _SwitchableActiveProvider(source),
            ),
            extensionManagerProvider.overrideWith(_EmptyManager.new),
          ],
        );
        addTearDown(container.dispose);
        container.listen<HomeState>(homeDataProvider, (_, _) {});
        await _flush();
        expect(container.read(homeDataProvider), isA<HomeSuccess>());

        await container
            .read(activeProviderProvider.notifier)
            .set(unavailable ? null : _FakeHomeSource());
        await _flush();
        final current = container.read(homeDataProvider);
        expect(
          current,
          unavailable ? isA<HomeNoProvider>() : isA<HomeSuccess>(),
        );
        source.news.complete(
          const ProviderNewsPage(
            items: [
              NewsItem(id: 'old', title: 'Old provider news', imageUrl: ''),
            ],
            nextOffset: 1,
            hasMore: false,
          ),
        );
        await _flush();
        expect(container.read(homeDataProvider), same(current));
      },
    );
  }

  for (final failure in [false, true]) {
    test(
      'home response after disposal is ignored (failure=$failure)',
      () async {
        final source = _DeferredHomeSource();
        final container = ProviderContainer(
          overrides: [
            activeProviderProvider.overrideWith(
              () => _SwitchableActiveProvider(source),
            ),
            extensionManagerProvider.overrideWith(_EmptyManager.new),
          ],
        );
        container.listen<HomeState>(homeDataProvider, (_, _) {});
        await _flush();
        container.dispose();
        if (failure) {
          source.home.completeError(StateError('Home failed'));
        } else {
          source.home.complete({
            'home': [
              MultimediaItem(title: 'Late', url: 'test://late', posterUrl: ''),
            ],
          });
        }
        await _flush();
      },
    );
  }

  test(
    'removing the selected provider invalidates an in-flight home response',
    () async {
      final source = _DeferredHomeSource();
      final container = ProviderContainer(
        overrides: [
          activeProviderProvider.overrideWith(
            () => _SwitchableActiveProvider(source),
          ),
          extensionManagerProvider.overrideWith(_EmptyManager.new),
        ],
      );
      addTearDown(container.dispose);
      container.listen<HomeState>(homeDataProvider, (_, _) {});
      await _flush();
      await container.read(activeProviderProvider.notifier).set(null);
      expect(container.read(homeDataProvider), isA<HomeNoProvider>());

      source.home.complete({
        'old': [
          MultimediaItem(title: 'stale', url: 'test://old', posterUrl: ''),
        ],
      });
      await _flush();
      expect(container.read(homeDataProvider), isA<HomeNoProvider>());
    },
  );

  TestWidgetsFlutterBinding.ensureInitialized();

  test('keeps loaded home data when the account revision bumps', () async {
    final source = _FakeHomeSource();
    final container = ProviderContainer(
      overrides: [
        activeProviderProvider.overrideWithValue(source),
        extensionManagerProvider.overrideWith(_EmptyManager.new),
      ],
    );
    addTearDown(container.dispose);

    final seen = <Type>[];
    container.listen<HomeState>(homeDataProvider, (previous, next) {
      seen.add(next.runtimeType);
    }, fireImmediately: true);

    await _flush();

    expect(container.read(homeDataProvider), isA<HomeSuccess>());
    expect(source.homeCalls, 1);

    container.read(accountDataRevisionProvider.notifier).bump();
    await _flush();

    expect(container.read(homeDataProvider), isA<HomeSuccess>());
    expect(source.homeCalls, 2);
    expect(seen.where((type) => type == HomeLoading).length, 1);
  });

  test('pull-to-refresh does not flash the home loading shimmer', () async {
    final source = _FakeHomeSource(homeDelay: const Duration(milliseconds: 20));
    final container = ProviderContainer(
      overrides: [
        activeProviderProvider.overrideWithValue(source),
        extensionManagerProvider.overrideWith(_EmptyManager.new),
      ],
    );
    addTearDown(container.dispose);

    container.listen<HomeState>(homeDataProvider, (previous, next) {});
    await Future<void>.delayed(const Duration(milliseconds: 40));
    expect(container.read(homeDataProvider), isA<HomeSuccess>());

    final seen = <Type>[];
    container.listen<HomeState>(homeDataProvider, (previous, next) {
      seen.add(next.runtimeType);
    });

    await container.read(homeDataProvider.notifier).fetch(keepCurrent: true);
    expect(container.read(homeDataProvider), isA<HomeSuccess>());
    expect(seen, isNot(contains(HomeLoading)));
  });

  test('home data stays cached after the home tab unsubscribes', () async {
    final source = _FakeHomeSource();
    final container = ProviderContainer(
      overrides: [
        activeProviderProvider.overrideWithValue(source),
        extensionManagerProvider.overrideWith(_EmptyManager.new),
      ],
    );
    addTearDown(container.dispose);

    final sub = container.listen<HomeState>(
      homeDataProvider,
      (previous, next) {},
    );
    await _flush();
    expect(container.read(homeDataProvider), isA<HomeSuccess>());
    sub.close();

    expect(container.read(homeDataProvider), isA<HomeSuccess>());
    expect(source.homeCalls, 1);
  });
}

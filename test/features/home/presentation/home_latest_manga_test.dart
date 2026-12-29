import 'dart:async';
import 'dart:convert';

import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/home/presentation/home_provider.dart';
import 'package:animewitcher/features/home/presentation/home_state.dart';
import 'package:animewitcher/features/settings/presentation/general_settings_provider.dart';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';

final class _LatestMangaFailsProvider extends AnimeWitcherProvider {
  @override
  String get packageName => 'home.latest.manga.fail';

  @override
  String get name => 'Fake';

  @override
  String get mainUrl => 'https://example.test';

  @override
  String get version => '1';

  @override
  List<String> get languages => const <String>['ar'];

  @override
  Set<ProviderType> get supportedTypes => const <ProviderType>{
    ProviderType.anime,
    ProviderType.manga,
  };

  @override
  Future<Map<String, List<MultimediaItem>>> getHome() async =>
      <String, List<MultimediaItem>>{
        'الحلقات الجديدة': <MultimediaItem>[
          MultimediaItem(
            title: 'Anime survives',
            url: 'https://example.test/anime',
            posterUrl: '',
          ),
        ],
      };

  @override
  Future<MangaLatestChapterPage> getLatestMangaPage({
    int offset = 0,
    int limit = 30,
  }) async {
    throw StateError('latest manga unavailable');
  }

  @override
  Future<List<MultimediaItem>> search(
    String query, {
    CancelToken? cancelToken,
  }) async => const <MultimediaItem>[];

  @override
  Future<MultimediaItem> getDetails(String url) async =>
      MultimediaItem(title: 'Details', url: url, posterUrl: '');

  @override
  Future<List<StreamResult>> loadStreams(String url) async =>
      const <StreamResult>[];
}

/// Answers the new manga chapters only when the test says so.
final class _SlowMangaProvider extends _LatestMangaFailsProvider {
  Completer<MangaLatestChapterPage> manga = Completer<MangaLatestChapterPage>();
  int mangaCalls = 0;

  @override
  Future<MangaLatestChapterPage> getLatestMangaPage({
    int offset = 0,
    int limit = 30,
  }) {
    mangaCalls++;
    return manga.future;
  }
}

final class _DeferredHomeProvider extends _SlowMangaProvider {
  final home = Completer<Map<String, List<MultimediaItem>>>();

  @override
  Future<Map<String, List<MultimediaItem>>> getHome() => home.future;
}

final class _AnimeOnlyProvider extends _LatestMangaFailsProvider {
  int mangaCalls = 0;
  @override
  String get packageName => 'alternate.anime';
  @override
  Set<ProviderType> get supportedTypes => const {ProviderType.anime};
  @override
  Future<MangaLatestChapterPage> getLatestMangaPage({
    int offset = 0,
    int limit = 30,
  }) async {
    mangaCalls++;
    throw StateError('wrong manga provider');
  }
}

final class _AnimeAndMangaProvider extends _AnimeOnlyProvider {
  @override
  Set<ProviderType> get supportedTypes => const {
    ProviderType.anime,
    ProviderType.manga,
  };
}

final class _NativeMangaProvider extends _SlowMangaProvider {
  @override
  String get packageName => 'com.fares669.animewitcher.native';
}

final class _Manager extends ExtensionManager {
  _Manager(this.manga, this.anime);
  final AnimeWitcherProvider manga;
  final AnimeWitcherProvider anime;
  @override
  List<AnimeWitcherProvider> build() => [manga, anime];
}

Future<void> _flush() async {
  await Future<void>.delayed(Duration.zero);
  await Future<void>.delayed(Duration.zero);
}

MangaLatestChapterPage _mangaPage(String title) => MangaLatestChapterPage(
  items: [
    MangaLatestChapter(
      manga: MultimediaItem(title: title, url: '/manga/$title', posterUrl: ''),
      chapter: const MangaChapter(
        id: '1',
        mangaId: 'm1',
        url: '/chapter',
        name: '1',
      ),
    ),
  ],
  nextOffset: 1,
  hasMore: false,
);

class _SeparateMangaTab extends Notifier<bool> {
  @override
  bool build() => true;

  void setVisible(bool visible) => state = visible;
}

final _separateMangaTabProvider = NotifierProvider<_SeparateMangaTab, bool>(
  _SeparateMangaTab.new,
);

void main() {
  test(
    'Home only loads the latest Manga rail when its own tab is hidden',
    () async {
      final provider = _SlowMangaProvider();
      final container = ProviderContainer(
        overrides: [
          activeProviderProvider.overrideWithValue(provider),
          extensionManagerProvider.overrideWith(
            () => _Manager(provider, provider),
          ),
          mangaHasOwnTabProvider.overrideWith(
            (ref) => ref.watch(_separateMangaTabProvider),
          ),
        ],
      );
      addTearDown(container.dispose);
      final home = container.read(homeDataProvider.notifier);
      await _flush();
      for (var index = 0; index < 3; index++) {
        await home.fetch(keepCurrent: true);
      }
      expect(provider.mangaCalls, 0);
      expect(
        (container.read(homeDataProvider) as HomeSuccess).latestManga,
        isEmpty,
      );

      final tab = container.read(_separateMangaTabProvider.notifier);
      tab.setVisible(false);
      await _flush();
      expect(provider.mangaCalls, 1);
      provider.manga.complete(_mangaPage('Latest manga'));
      await _flush();
      expect(
        (container.read(homeDataProvider) as HomeSuccess).latestManga,
        isNotEmpty,
      );

      tab.setVisible(true);
      await _flush();
      expect(
        (container.read(homeDataProvider) as HomeSuccess).latestManga,
        isEmpty,
      );
      expect(provider.mangaCalls, 1);
    },
  );

  test('revealing Home Manga restores its existing snapshot before refreshing', () async {
    final provider = _SlowMangaProvider();
    final storage = MemoryStorageService();
    final cached = _mangaPage('Cached chapter').items.single;
    await storage.setString(
      'home_chapters_snapshot_v1:${provider.packageName}',
      jsonEncode([{'manga': cached.manga, 'chapter': cached.chapter}]),
    );
    final container = ProviderContainer(overrides: [
      activeProviderProvider.overrideWithValue(provider),
      extensionManagerProvider.overrideWith(() => _Manager(provider, provider)),
      mangaHasOwnTabProvider.overrideWith(
        (ref) => ref.watch(_separateMangaTabProvider),
      ),
      storageServiceProvider.overrideWithValue(storage),
    ]);
    addTearDown(container.dispose);
    container.read(homeDataProvider);
    await _flush();
    HomeSuccess shown() => container.read(homeDataProvider) as HomeSuccess;
    expect(shown().latestManga, isEmpty);
    expect(provider.mangaCalls, 0);

    final tab = container.read(_separateMangaTabProvider.notifier);
    tab.setVisible(false);
    await _flush();
    expect(provider.mangaCalls, 1);
    expect(shown().latestManga.single.manga.title, 'Cached chapter');

    tab.setVisible(true);
    await _flush();
    expect(shown().latestManga, isEmpty);
    provider.manga.complete(_mangaPage('Result after hiding'));
    await _flush();
    expect(shown().latestManga, isEmpty);
    expect(provider.mangaCalls, 1);
    expect(storage.getString('home_chapters_snapshot_v1:${provider.packageName}'),
        contains('Cached chapter'));
  });

  test(
    'manga arriving before anime home is included in its final state',
    () async {
      final provider = _DeferredHomeProvider();
      final container = ProviderContainer(
        overrides: [
          activeProviderProvider.overrideWithValue(provider),
          extensionManagerProvider.overrideWith(
            () => _Manager(provider, provider),
          ),
        ],
      );
      addTearDown(container.dispose);
      container.listen<HomeState>(homeDataProvider, (_, _) {});
      await _flush();
      provider.manga.complete(_mangaPage('Early manga'));
      await _flush();
      expect(container.read(homeDataProvider), isA<HomeLoading>());
      provider.home.complete({'anime': []});
      await _flush();
      expect(
        (container.read(
          homeDataProvider,
        ) as HomeSuccess).latestManga.single.manga.title,
        'Early manga',
      );
    },
  );

  test('a manga response after home disposal is ignored', () async {
    final provider = _SlowMangaProvider();
    final container = ProviderContainer(
      overrides: [
        activeProviderProvider.overrideWithValue(provider),
        extensionManagerProvider.overrideWith(
          () => _Manager(provider, provider),
        ),
      ],
    );
    container.listen<HomeState>(homeDataProvider, (_, _) {});
    await _flush();
    container.dispose();
    provider.manga.complete(_mangaPage('Late manga'));
    await _flush();
  });

  test('a late manga response cannot replace a newer fetch', () async {
    final provider = _SlowMangaProvider();
    final container = ProviderContainer(
      overrides: [
        activeProviderProvider.overrideWithValue(provider),
        extensionManagerProvider.overrideWith(
          () => _Manager(provider, provider),
        ),
      ],
    );
    addTearDown(container.dispose);
    container.listen<HomeState>(homeDataProvider, (_, _) {});
    await _flush();
    final oldManga = provider.manga;
    provider.manga = Completer<MangaLatestChapterPage>();
    await container.read(homeDataProvider.notifier).fetch(keepCurrent: true);
    provider.manga.complete(_mangaPage('New manga'));
    await _flush();
    oldManga.complete(_mangaPage('Stale manga'));
    await _flush();
    expect(
      (container.read(
        homeDataProvider,
      ) as HomeSuccess).latestManga.single.manga.title,
      'New manga',
    );
  });

  test(
    'latest manga stays on its own source when anime provider changes',
    () async {
      final manga = _SlowMangaProvider();
      final anime = _AnimeOnlyProvider();
      final container = ProviderContainer(
        overrides: [
          activeProviderProvider.overrideWithValue(anime),
          extensionManagerProvider.overrideWith(() => _Manager(manga, anime)),
        ],
      );
      addTearDown(container.dispose);
      container.listen<HomeState>(homeDataProvider, (_, _) {});
      await _flush();
      expect(anime.mangaCalls, 0);
      manga.manga.complete(
        MangaLatestChapterPage(
          items: [
            MangaLatestChapter(
              manga: MultimediaItem(
                title: 'Manga',
                url: '/manga',
                posterUrl: '',
              ),
              chapter: const MangaChapter(
                id: '1',
                mangaId: 'm1',
                url: '/chapter',
                name: '1',
              ),
            ),
          ],
          nextOffset: 1,
          hasMore: false,
        ),
      );
      await _flush();
      expect(
        (container.read(homeDataProvider) as HomeSuccess).latestManga,
        hasLength(1),
      );
    },
  );

  test(
    'active anime provider cannot replace the independent native manga source',
    () async {
      final manga = _NativeMangaProvider();
      final anime = _AnimeAndMangaProvider();
      final container = ProviderContainer(
        overrides: [
          activeProviderProvider.overrideWithValue(anime),
          extensionManagerProvider.overrideWith(() => _Manager(manga, anime)),
        ],
      );
      addTearDown(container.dispose);
      container.listen<HomeState>(homeDataProvider, (_, _) {});
      await _flush();
      expect(anime.mangaCalls, 0);
      manga.manga.complete(_mangaPage('Native manga'));
      await _flush();
      expect(
        (container.read(
          homeDataProvider,
        ) as HomeSuccess).latestManga.single.manga.title,
        'Native manga',
      );
    },
  );

  test('latest manga failure does not fail anime home', () async {
    final provider = _LatestMangaFailsProvider();
    final container = ProviderContainer(
      overrides: [
        activeProviderProvider.overrideWithValue(provider),
        extensionManagerProvider.overrideWith(
          () => _Manager(provider, provider),
        ),
      ],
    );
    addTearDown(container.dispose);

    container.listen<HomeState>(homeDataProvider, (_, _) {});
    await _flush();

    final state = container.read(homeDataProvider);
    expect(state, isA<HomeSuccess>());
    final success = state as HomeSuccess;
    expect(
      success.data.values.expand((items) => items).single.title,
      'Anime survives',
    );
    expect(success.latestManga, isEmpty);
  });

  test('home shows before a slow manga answer, which joins it later', () async {
    final provider = _SlowMangaProvider();
    final container = ProviderContainer(
      overrides: [
        activeProviderProvider.overrideWithValue(provider),
        extensionManagerProvider.overrideWith(
          () => _Manager(provider, provider),
        ),
      ],
    );
    addTearDown(container.dispose);

    container.listen<HomeState>(homeDataProvider, (_, _) {});
    await _flush();

    // The anime rows are on screen while the manga is still coming.
    final early = container.read(homeDataProvider);
    expect(early, isA<HomeSuccess>());
    expect((early as HomeSuccess).latestManga, isEmpty);

    provider.manga.complete(
      MangaLatestChapterPage(
        items: <MangaLatestChapter>[
          MangaLatestChapter(
            manga: MultimediaItem(
              title: 'Manga',
              url: 'https://example.test/manga',
              posterUrl: '',
            ),
            chapter: const MangaChapter(
              id: '1',
              mangaId: 'm1',
              url: 'chapter://1',
              name: '1',
              number: 1,
            ),
          ),
        ],
        nextOffset: 1,
        hasMore: false,
      ),
    );
    await _flush();

    final late = container.read(homeDataProvider) as HomeSuccess;
    expect(late.latestManga, hasLength(1));
    expect(
      late.data.values.expand((items) => items).single.title,
      'Anime survives',
    );
  });
}

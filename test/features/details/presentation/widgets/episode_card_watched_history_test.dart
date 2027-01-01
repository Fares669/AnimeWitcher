import 'dart:io';

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/storage/episode_watch_repository.dart';
import 'package:animewitcher/core/storage/history_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/details/presentation/details_controller.dart';
import 'package:animewitcher/features/details/presentation/downloaded_file_provider.dart';
import 'package:animewitcher/features/details/presentation/widgets/episode_card.dart';
import 'package:animewitcher/features/library/presentation/downloads_provider.dart';
import 'package:animewitcher/features/library/presentation/history_provider.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../../support/memory_storage_service.dart';

class _TestDownloads extends DownloadsNotifier {
  @override
  Future<List<DownloadItem>> build() async => const [];
}

class _TestFiles extends DownloadedFiles {
  @override
  Map<String, File?> build() => const {};

  @override
  Future<void> checkFile(MultimediaItem item, {Episode? episode}) async {}
}

class _TestDetails extends DetailsController {
  @override
  DetailsState build(String itemUrl) => const DetailsState();
}

class _TestHistorySnapshots extends WatchHistory {
  @override
  List<HistoryItem> build() => const [];
}

class _HistoryReads extends HistoryRepository {
  _HistoryReads(super.storage, super.account, this.active);

  final HistoryItem active;
  final positions = <String, int>{};
  final meterInputs = <String, (int, int)>{};
  final durationReads = <String, int>{};
  final positionReads = <String, int>{};
  int badgeReads = 0;

  @override
  HistoryItem? getWatchHistoryItem(MultimediaItem item) {
    expectSync(item, same(active.item));
    badgeReads++;
    return active;
  }

  @override
  int getEpisodePosition(
    String url, {
    String? mainUrl,
    int? season,
    int? episode,
  }) {
    expectSync((mainUrl, season, episode), (active.item.url, 1, positions[url]));
    positionReads.update(url, (value) => value + 1, ifAbsent: () => 1);
    return meterInputs[url]!.$1;
  }

  @override
  int getEpisodeDuration(
    String url, {
    String? mainUrl,
    int? season,
    int? episode,
  }) {
    expectSync((mainUrl, season, episode), (active.item.url, 1, positions[url]));
    durationReads.update(url, (value) => value + 1, ifAbsent: () => 1);
    return meterInputs[url]!.$2;
  }
}

class _ExplicitMarks extends EpisodeWatchRepository {
  _ExplicitMarks(
    super.storage,
    super.history,
    super.account,
    super.onChange,
    this.marks,
  );

  final Map<String, bool> marks;

  @override
  bool? getExplicitState(String mainUrl, Episode episode) => marks[episode.url];
}

void main() {
  testWidgets('watched episode cards skip unused meter and badge history', (
    tester,
  ) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(1280, 720);
    addTearDown(tester.view.reset);
    final show = MultimediaItem(
      title: 'Anime',
      url: 'https://animewitcher.com/watch/details07',
      posterUrl: '',
    );
    final storage = MemoryStorageService();
    final explicit = <String, bool>{};
    final urlFixture = <String, (int, int)>{};
    final rows = <Episode>[];
    Episode add(String id, int seconds, {bool? watched}) {
      final url = 'https://animewitcher.com/watch/details07/$id';
      if (watched != null) explicit[url] = watched;
      urlFixture[url] = (seconds, 100);
      final row = Episode(
        name: id,
        url: url,
        season: 1,
        episode: rows.length + 1,
      );
      rows.add(row);
      return row;
    }

    final explicitWatch = [
      for (var i = 0; i < 8; i++) add('explicit-$i', 25, watched: true),
    ];
    final inferred = [for (var i = 0; i < 4; i++) add('inferred-$i', 96)];
    final partial = [for (var i = 0; i < 4; i++) add('partial-$i', 40)];
    final explicitNonwatch = add('explicit-false', 96, watched: false);
    final last = add('last', 0);
    final untouched = add('untouched', 0);
    final lastWatched = HistoryItem(
      item: show,
      position: 0,
      duration: 100,
      season: 1,
      episode: last.episode,
      timestamp: 0,
    );
    late _HistoryReads history;
    final container = ProviderContainer(
      overrides: [
        storageServiceProvider.overrideWithValue(storage),
        downloadsProvider.overrideWith(_TestDownloads.new),
        downloadedFilesProvider.overrideWith(_TestFiles.new),
        watchHistoryProvider.overrideWith(_TestHistorySnapshots.new),
        detailsControllerProvider.overrideWith2((_) => _TestDetails()),
        historyRepositoryProvider.overrideWith((ref) {
          history = _HistoryReads(
            storage,
            ref.watch(animeWitcherAccountServiceProvider),
            lastWatched,
          );
          history.positions.addEntries(
            rows.map((row) => MapEntry(row.url, row.episode)),
          );
          history.meterInputs.addAll(urlFixture);
          return history;
        }),
        episodeWatchRepositoryProvider.overrideWith(
          (ref) => _ExplicitMarks(
            storage,
            ref.watch(historyRepositoryProvider),
            ref.watch(animeWitcherAccountServiceProvider),
            () {},
            explicit,
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          locale: const Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: ThemeData.dark(),
          home: Scaffold(
            body: SingleChildScrollView(
              child: Column(
                children: [
                  for (final row in rows)
                    EpisodeCard(
                      key: ValueKey(row.url),
                      episode: row,
                      parentItem: show,
                      plain: true,
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final l10n = AppLocalizations.of(
      tester.element(find.byKey(ValueKey(last.url))),
    )!;
    void verify(Episode row, double? progress, String? status) {
      final card = find.byKey(ValueKey(row.url));
      final meter = find.descendant(
        of: card,
        matching: find.byType(LinearProgressIndicator),
      );
      if (progress == null) {
        expect(meter, findsNothing);
      } else {
        expect(tester.widget<LinearProgressIndicator>(meter).value, progress);
      }
      for (final value in [l10n.watched, l10n.watching, l10n.lastWatched]) {
        expect(
          find.descendant(of: card, matching: find.text(value.toUpperCase())),
          value == status ? findsOneWidget : findsNothing,
        );
      }
    }

    for (final row in [...explicitWatch, ...inferred]) {
      verify(row, 1.0, l10n.watched);
    }
    for (final row in partial) {
      verify(row, 0.4, l10n.watching);
    }
    verify(explicitNonwatch, 0.96, l10n.watching);
    verify(last, null, l10n.lastWatched);
    verify(untouched, null, null);

    history.badgeReads = 0;
    history.durationReads.clear();
    history.positionReads.clear();
    for (var i = 0; i < 8; i++) {
      container.read(episodeWatchRevisionProvider.notifier).bump();
      await tester.pumpAndSettle();
    }
    const stock = bool.fromEnvironment('AW_DETAILS07_STOCK');
    expect(history.badgeReads, (stock ? rows.length : 7) * 8);
    for (final (rows, reads) in [
      (explicitWatch, stock ? 8 : 0),
      (inferred, stock ? 16 : 8),
      (partial, 16),
      ([explicitNonwatch], 8),
      ([last, untouched], 16),
    ]) {
      for (final row in rows) {
        expect(history.durationReads[row.url] ?? 0, reads, reason: row.url);
        expect(history.positionReads[row.url] ?? 0, reads, reason: row.url);
      }
    }
    debugPrint(
      'DETAILS07_HISTORY badge=${history.badgeReads} '
      'positions=${history.positionReads.values.fold(0, (a, b) => a + b)} '
      'durations=${history.durationReads.values.fold(0, (a, b) => a + b)}',
    );

    final changed = explicitWatch.first;
    explicit[changed.url] = false;
    container.read(episodeWatchRevisionProvider.notifier).bump();
    await tester.pumpAndSettle();
    verify(changed, 0.25, l10n.watching);
    explicit[changed.url] = true;
    container.read(episodeWatchRevisionProvider.notifier).bump();
    await tester.pumpAndSettle();
    verify(changed, 1.0, l10n.watched);
    expect(tester.takeException(), isNull);
  });
}

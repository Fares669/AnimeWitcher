// The actual screen and notifier/manager are never overridden.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/providers/episode_sort_provider.dart';
import 'package:animewitcher/core/services/download_v2/background_downloader_gateway.dart';
import 'package:animewitcher/core/services/download_v2/download_manager_v2.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_identity.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_models.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_provider.dart';
import 'package:animewitcher/core/services/download_v2/logical_download_store_v2.dart';
import 'package:animewitcher/core/storage/episode_watch_repository.dart';
import 'package:animewitcher/core/storage/history_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/details/presentation/playback_launcher.dart';
import 'package:animewitcher/features/library/presentation/downloads_provider.dart';
import 'package:animewitcher/features/library/presentation/downloads_screen.dart';
import 'package:animewitcher/features/library/presentation/widgets/completed_download_episode_card.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:background_downloader/background_downloader.dart'
    show TaskStatus;
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import '../../../core/services/download_v2/download_v2_test_support.dart';
import '../../../support/manga_image_fixtures.dart';
import '../../../support/memory_storage_service.dart';
import '../../../support/test_fonts.dart';
import '../../../support/widget_completion.dart';

const _title = 'أرشيف مسلسل طويل';
const _media = 'anime://completed-livewriter-fixture';
const _frame = ValueKey('completed-livewriter-frame');
const _bytes = [1, 2, 3];
const _ticks = 16;

class _Paths extends PathProviderPlatform {
  _Paths(this.root);
  final String root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
  @override
  Future<String?> getApplicationDocumentsPath() async => root;
  @override
  Future<String?> getTemporaryPath() async => root;
}

class _Metadata extends MemoryStorageService {
  final rows = <String, Map<String, dynamic>>{};
  @override
  Future<Map<String, Map<String, dynamic>>> getAllDownloadMetadata() async =>
      Map.of(rows);

  @override
  Future<void> setPlayerSetting(String key, dynamic value) async {
    settings[key] = value;
  }

  @override
  T? getPlayerSetting<T>(String key, {T? defaultValue}) =>
      (settings[key] as T?) ?? defaultValue;
}

class _HistoryProbe implements HistoryRepository {
  int seriesReads = 0;
  @override
  List<HistoryItem> getWatchHistory() => const [];
  @override
  HistoryItem? getWatchHistoryItem(MultimediaItem item) {
    if (item.url == _media) seriesReads++;
    return null;
  }

  @override
  int getEpisodePosition(
    String url, {
    String? mainUrl,
    int? season,
    int? episode,
  }) => 0;
  @override
  int getEpisodeDuration(
    String url, {
    String? mainUrl,
    int? season,
    int? episode,
  }) => 0;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Watch implements EpisodeWatchRepository {
  @override
  bool? getExplicitState(String mainUrl, Episode episode) => null;
  @override
  bool isWatched(String mainUrl, Episode episode) => false;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Playback extends PlaybackLauncher {
  _Playback(super.ref);
  final opened = <String?>[];
  @override
  Future<void> playDownloaded(
    BuildContext context,
    String url, {
    required MultimediaItem Function() prepareBaseItem,
    required Future<String?> Function() resolveUrl,
    Episode? episode,
    Future<void> Function()? onMissingFile,
    bool Function()? canContinue,
  }) async {
    prepareBaseItem();
    opened.add(await resolveUrl());
  }
}

class _LocalGateway implements BackgroundDownloaderGateway {
  _Handle? handle;
  @override
  Future<void> initialize() async {}
  @override
  Future<List<DownloadTransportHandle>> rehydrate() async => const [];
  @override
  Future<DownloadTransportHandle?> attach(String taskId) async =>
      handle?.taskId == taskId ? handle : null;
  @override
  Future<void> removeTracking(String taskId) async {}
  @override
  Future<DownloadTransportHandle> start(DownloadTaskSpecV2 spec) async =>
      handle = _Handle(spec.taskId);
}

class _Handle implements DownloadTransportHandle {
  _Handle(this.taskId) {
    current = DownloadTransportSnapshot(
      taskId: taskId,
      status: DownloadTransportStatus.running,
      progress: 0,
    );
  }
  @override
  final String taskId;
  @override
  late DownloadTransportSnapshot current;
  final events = StreamController<DownloadTransportSnapshot>.broadcast(
    sync: true,
  );
  @override
  Stream<DownloadTransportSnapshot> get snapshots => events.stream;
  void publish(double progress, {bool complete = false}) {
    current = DownloadTransportSnapshot(
      taskId: taskId,
      status: complete
          ? DownloadTransportStatus.complete
          : DownloadTransportStatus.running,
      progress: progress,
      totalBytes: _bytes.length,
      transferredBytes: (progress * _bytes.length).round(),
    );
    events.add(current);
  }

  @override
  Future<bool> pause() async => false;
  @override
  Future<bool> resume() async => false;
  @override
  Future<bool> cancel() async => false;
}

LogicalDownloadRecordV2 _record(
  Directory dir,
  int ordinal, {
  required bool saved,
}) {
  final unit = 'fixture://episode/$ordinal';
  final id = logicalDownloadIdFor(
    animeId: _media,
    episodeKey: unit,
    variantKey: 'original',
  );
  return LogicalDownloadRecordV2(
    schemaVersion: kLogicalDownloadSchemaVersionV2,
    logicalId: id,
    mediaId: _media,
    unitKey: unit,
    variantKey: 'original',
    generation: 1,
    taskId: taskIdForGeneration(id, 1),
    intent: DownloadUserIntent.active,
    destinationPath: '${dir.path}/episode-$ordinal.mp4',
    sourceDescriptor: const {},
    expectedBytes: _bytes.length,
    updatedAtMillis: ordinal,
    completedAtMillis: saved ? ordinal : null,
  );
}

Future<void> _seed(
  Directory root,
  _Metadata metadata,
  InMemoryLogicalDownloadStoreV2 store,
  LogicalDownloadRecordV2 record,
  int n, {
  required bool saved,
}) async {
  if (saved) {
    await File(record.destinationPath).writeAsBytes(_bytes);
    await store.put(record);
  }
  final owned = Directory(
    '${root.path}/download_artwork_v2/${sha256.convert(utf8.encode(record.logicalId.value))}',
  );
  await owned.create(recursive: true);
  await File('${owned.path}/poster.img').writeAsBytes(tinyMangaJpeg);
  await File('${owned.path}/episode.img').writeAsBytes(tinyMangaPng);
  metadata.rows[record.logicalId.value] = {
    'logicalId': record.logicalId.value,
    'trackingUrl': record.unitKey,
    'timestamp': n,
    'item': MultimediaItem(title: _title, url: _media, posterUrl: '').toJson(),
    'episode': Episode(
      name: 'أرشيف محلي $n',
      url: record.unitKey,
      season: 1,
      episode: n,
    ).toJson(),
  };
}

Future<String> _pixels(WidgetTester tester) async {
  final layer = tester.renderObject<RenderRepaintBoundary>(find.byKey(_frame));
  return (await tester.runAsync(() async {
    final image = await layer.toImage();
    try {
      final rgba = (await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
      return sha256
          .convert(
            rgba.buffer.asUint8List(rgba.offsetInBytes, rgba.lengthInBytes),
          )
          .toString();
    } finally {
      image.dispose();
    }
  }))!;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final count in [1, 48]) {
    testWidgets(
      'actual Completed archive builds behind live writer: $count saved episodes',
      (tester) async {
        tester.view.physicalSize = const Size(430, 940);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.runAsync(TestFonts.loadWalkthroughFonts);
        final root = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('aw-completed-traffic-'),
        ))!;
        final previousPaths = PathProviderPlatform.instance;
        PathProviderPlatform.instance = _Paths(root.path);
        final store = InMemoryLogicalDownloadStoreV2();
        final metadata = _Metadata();
        final gateway = _LocalGateway();
        final resolver = StaticSourceResolverV2(expectedBytes: _bytes.length);
        final manager = DownloadManagerV2(
          store: store,
          gateway: gateway,
          sourceResolver: resolver,
        );
        final history = _HistoryProbe();
        late _Playback playback;
        final container = ProviderContainer(
          overrides: [
            downloadManagerV2Provider.overrideWithValue(manager),
            logicalDownloadStoreV2Provider.overrideWithValue(store),
            storageServiceProvider.overrideWithValue(metadata),
            historyRepositoryProvider.overrideWithValue(history),
            episodeWatchRepositoryProvider.overrideWithValue(_Watch()),
            playbackLauncherProvider.overrideWith(
              (ref) => playback = _Playback(ref),
            ),
          ],
        );
        try {
          final saved = [
            for (var n = 1; n <= count; n++) _record(root, n, saved: true),
          ];
          final live = _record(root, count + 1, saved: false);
          await tester.runAsync(() async {
            for (var i = 0; i < saved.length; i++) {
              await _seed(root, metadata, store, saved[i], i + 1, saved: true);
            }
            await _seed(root, metadata, store, live, count + 1, saved: false);
            await manager.initialize();
            await manager.start(
              DownloadStartRequestV2(
                logicalId: live.logicalId,
                mediaId: live.mediaId,
                unitKey: live.unitKey,
                variantKey: live.variantKey,
                destinationPath: live.destinationPath,
                sourceDescriptor: const {},
                allowPause: true,
                retries: 0,
                parallelChunks: 1,
                expectedBytes: _bytes.length,
              ),
            );
          });
          expect(resolver.calls, 1);
          final projected = await pumpUntilFuture(
            tester,
            container.read(downloadsProvider.future),
            'real Downloads durable projection',
          );
          expect(projected, hasLength(count + 1));
          expect(
            projected.where((row) => row.status == TaskStatus.complete),
            hasLength(count),
          );
          final writer = gateway.handle!;
          container.read(playbackLauncherProvider);
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: const MaterialApp(
                locale: Locale('ar'),
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                home: RepaintBoundary(key: _frame, child: DownloadsScreen()),
              ),
            ),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.text('المكتملة'));
          await tester.pumpAndSettle();
          final cards = find.byType(CompletedDownloadEpisodeCard);
          expect(
            cards,
            findsNothing,
            reason: 'collapsed archive must stay lazy',
          );
          await tester.tap(find.text(_title));
          await tester.pumpAndSettle();
          expect(cards, findsNWidgets(count));
          final art = tester
              .widgetList<FutureBuilder<File?>>(
                find.byWidgetPredicate(
                  (widget) => widget is FutureBuilder<File?>,
                ),
              )
              .map((w) => w.future)
              .whereType<Future<File?>>();
          await pumpUntilFuture(
            tester,
            Future.wait(art),
            'offline retained card artwork',
          );
          await pumpUntil(
            tester,
            () =>
                tester
                    .widgetList<RawImage>(find.byType(RawImage))
                    .where((w) => w.image != null)
                    .length >=
                2,
            'retained decoded poster and episode',
          );
          await tester.pumpAndSettle();
          List<CompletedDownloadEpisodeCard> configurations() =>
              tester.widgetList<CompletedDownloadEpisodeCard>(cards).toList();
          List<String> order() =>
              configurations().map((w) => w.item.id).toList();
          final ascending = saved.map((r) => r.taskId).toList(growable: false);
          expect(order(), ascending);
          final before = await _pixels(tester);
          var previous = configurations();
          int replacements = 0;
          history.seriesReads = 0;
          for (var i = 1; i <= _ticks; i++) {
            final progress = i / 20;
            writer.publish(progress);
            await pumpUntil(tester, () {
              final rows = container.read(downloadsProvider).value;
              return rows?.any(
                    (row) =>
                        row.id == writer.taskId && row.progress == progress,
                  ) ??
                  false;
            }, 'real live writer progress $i');
            await tester.pump(const Duration(milliseconds: 16));
            final next = configurations();
            expect(next, hasLength(previous.length));
            expect(next.map((w) => w.item.id), ascending);
            for (var j = 0; j < next.length; j++) {
              if (!identical(next[j], previous[j])) replacements++;
            }
            previous = next;
          }
          final historyReads = history.seriesReads;
          expect(replacements, 0);
          expect(historyReads, 0);
          expect(await _pixels(tester), before);
          print(
            'COMPLETED_LIVEWRITER_CANDIDATE rows=$count ticks=$_ticks replacements=$replacements history=$historyReads rgba=$before',
          );

          final first = find.byKey(ValueKey(saved.first.taskId));
          await tester.longPress(first);
          await tester.pumpAndSettle();
          expect(
            find.byKey(const ValueKey('downloads-selection-bar')),
            findsOneWidget,
          );
          expect(
            tester.widget<CompletedDownloadEpisodeCard>(first).selected,
            isTrue,
          );
          await tester.tap(
            find.byKey(const ValueKey('downloads-clear-selection')),
          );
          await tester.pumpAndSettle();
          expect(
            tester.widget<CompletedDownloadEpisodeCard>(first).selected,
            isFalse,
          );
          await tester.tap(first);
          await pumpUntil(
            tester,
            () => playback.opened.isNotEmpty,
            'actual owned episode lookup',
          );
          expect(playback.opened, [saved.first.destinationPath]);

          container
              .read(episodeSortAscendingProvider.notifier)
              .setAscending(false);
          await tester.pumpAndSettle();
          expect(order(), ascending.reversed);
          await tester.tap(find.text('التنزيلات'));
          await tester.pumpAndSettle();
          expect(find.text('0×  80%'), findsOneWidget);
          await tester.runAsync(
            () => File(live.destinationPath).writeAsBytes(_bytes, flush: true),
          );
          writer.publish(1, complete: true);
          await pumpUntil(
            tester,
            () =>
                container
                    .read(downloadsProvider)
                    .value
                    ?.any(
                      (row) =>
                          row.id == writer.taskId &&
                          row.status == TaskStatus.complete,
                    ) ??
                false,
            'verified live completion enters actual Downloads',
          );
          await tester.tap(find.text('المكتملة'));
          await tester.pumpAndSettle();
          if (cards.evaluate().isEmpty) {
            await tester.tap(find.text(_title));
            await tester.pumpAndSettle();
          }
          expect(order(), [writer.taskId, ...ascending.reversed]);
          expect(tester.takeException(), isNull);
        } finally {
          await tester.pumpWidget(const SizedBox.shrink());
          container.dispose();
          await tester.pump(const Duration(seconds: 10));
          await tester.runAsync(() async {
            await manager.dispose();
            await gateway.handle?.events.close();
            PathProviderPlatform.instance = previousPaths;
            await root.delete(recursive: true);
          });
        }
      },
    );
  }
}
